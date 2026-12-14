import {
  createPublicClient,
  encodeAbiParameters,
  getAddress,
  hashTypedData,
  http,
  keccak256,
  parseAbi,
  toHex,
  type Address,
  type Hex,
  type PublicClient,
} from "viem";
import { base } from "viem/chains";

const SETTLEMENT: Address = "0x9008D19f58AAbD9eD0D60971565AA8510560ab41";
const MAGIC_VALUE = "0x1626ba7e";
const AUCTION_LENGTH = 86_400n;
const COW_API = "https://api.cow.fi/base/api/v1";

const auctionAbi = parseAbi([
  "function want() view returns (address)",
  "function receiver() view returns (address)",
  "function getAllEnabledAuctions() view returns (address[])",
  "function available(address) view returns (uint256)",
  "function kicked(address) view returns (uint256)",
  "function getAmountNeeded(address,uint256) view returns (uint256)",
  "function isValidSignature(bytes32,bytes) view returns (bytes4)",
]);

const ORDER_TYPES = {
  Order: [
    { name: "sellToken", type: "address" },
    { name: "buyToken", type: "address" },
    { name: "receiver", type: "address" },
    { name: "sellAmount", type: "uint256" },
    { name: "buyAmount", type: "uint256" },
    { name: "validTo", type: "uint32" },
    { name: "appData", type: "bytes32" },
    { name: "feeAmount", type: "uint256" },
    { name: "kind", type: "string" },
    { name: "partiallyFillable", type: "bool" },
    { name: "sellTokenBalance", type: "string" },
    { name: "buyTokenBalance", type: "string" },
  ],
} as const;

const ORDER_TUPLE = [
  {
    type: "tuple",
    components: [
      { name: "sellToken", type: "address" },
      { name: "buyToken", type: "address" },
      { name: "receiver", type: "address" },
      { name: "sellAmount", type: "uint256" },
      { name: "buyAmount", type: "uint256" },
      { name: "validTo", type: "uint32" },
      { name: "appData", type: "bytes32" },
      { name: "feeAmount", type: "uint256" },
      { name: "kind", type: "bytes32" },
      { name: "partiallyFillable", type: "bool" },
      { name: "sellTokenBalance", type: "bytes32" },
      { name: "buyTokenBalance", type: "bytes32" },
    ],
  },
] as const;

const ZERO_HASH: Hex = `0x${"0".repeat(64)}`;

export type Config = {
  client: PublicClient;
  auctions: Address[];
  slippageBps: bigint;
  ttlSeconds: bigint;
  dryRun: boolean;
};

export type Result = {
  auction: Address;
  token: Address;
  action: "posted" | "validated" | "skipped" | "error";
  reason?: string;
  uid?: string;
  sellAmount?: string;
  buyAmount?: string;
  minBuyAmount?: string;
  quoteBuyAmount?: string;
  validTo?: number;
};

async function cow<T>(path: string, body?: unknown): Promise<T> {
  const res = await fetch(`${COW_API}${path}`, {
    method: body ? "POST" : "GET",
    headers: { "content-type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`cow ${path} ${res.status}: ${text}`);
  return JSON.parse(text) as T;
}

async function hasOpenOrder(auction: Address, token: Address, now: bigint) {
  const orders = await cow<{ sellToken: string; status: string; validTo: number }[]>(
    `/account/${auction}/orders?limit=100`,
  );
  return orders.some(
    (o) => o.status === "open" && getAddress(o.sellToken) === token && BigInt(o.validTo) > now,
  );
}

async function processToken(cfg: Config, auction: Address, want: Address, receiver: Address, token: Address) {
  const { client } = cfg;
  const read = (functionName: any, args: any[] = []) =>
    client.readContract({ address: auction, abi: auctionAbi, functionName, args }) as Promise<any>;

  const sellAmount: bigint = await read("available", [token]);
  if (sellAmount === 0n) return { action: "skipped", reason: "nothing available" } as const;

  const [kicked, minBuyAmount, block]: [bigint, bigint, { timestamp: bigint }] = await Promise.all([
    read("kicked", [token]),
    read("getAmountNeeded", [token, sellAmount]),
    client.getBlock(),
  ]);
  const now = block.timestamp;
  if (minBuyAmount === 0n) return { action: "skipped", reason: "auction price is zero" } as const;

  if (!cfg.dryRun && (await hasOpenOrder(auction, token, now))) {
    return { action: "skipped", reason: "open order exists" } as const;
  }

  const { quote } = await cow<{ quote: { buyAmount: string } }>("/quote", {
    sellToken: token,
    buyToken: want,
    from: auction,
    receiver,
    sellAmountBeforeFee: sellAmount.toString(),
    kind: "sell",
    signingScheme: "eip1271",
    onchainOrder: false,
    partiallyFillable: false,
  });
  const quoteBuyAmount = BigInt(quote.buyAmount);
  const amounts = {
    sellAmount: sellAmount.toString(),
    minBuyAmount: minBuyAmount.toString(),
    quoteBuyAmount: quoteBuyAmount.toString(),
  };
  if (quoteBuyAmount < minBuyAmount) {
    return { action: "skipped", reason: "auction price above market", ...amounts } as const;
  }

  const withSlippage = (quoteBuyAmount * (10_000n - cfg.slippageBps)) / 10_000n;
  const buyAmount = withSlippage > minBuyAmount ? withSlippage : minBuyAmount;
  const deadline = kicked + AUCTION_LENGTH - 60n;
  const validTo = Number(now + cfg.ttlSeconds < deadline ? now + cfg.ttlSeconds : deadline);

  const message = {
    sellToken: token,
    buyToken: want,
    receiver,
    sellAmount,
    buyAmount,
    validTo,
    appData: ZERO_HASH,
    feeAmount: 0n,
    kind: "sell",
    partiallyFillable: true,
    sellTokenBalance: "erc20",
    buyTokenBalance: "erc20",
  } as const;

  const hash = hashTypedData({
    domain: { name: "Gnosis Protocol", version: "v2", chainId: base.id, verifyingContract: SETTLEMENT },
    types: ORDER_TYPES,
    primaryType: "Order",
    message,
  });
  const signature = encodeAbiParameters(ORDER_TUPLE, [
    {
      ...message,
      kind: keccak256(toHex("sell")),
      sellTokenBalance: keccak256(toHex("erc20")),
      buyTokenBalance: keccak256(toHex("erc20")),
    },
  ]);

  const magic: Hex = await read("isValidSignature", [hash, signature]);
  if (magic !== MAGIC_VALUE) throw new Error(`isValidSignature returned ${magic}`);

  const order = { ...amounts, buyAmount: buyAmount.toString(), validTo };
  if (cfg.dryRun) return { action: "validated", ...order } as const;

  const uid = await cow<string>("/orders", {
    ...message,
    sellAmount: sellAmount.toString(),
    buyAmount: buyAmount.toString(),
    feeAmount: "0",
    signingScheme: "eip1271",
    signature,
    from: auction,
  });
  return { action: "posted", uid, ...order } as const;
}

export async function runOnce(cfg: Config): Promise<Result[]> {
  const results: Result[] = [];
  for (const auction of cfg.auctions) {
    const read = (functionName: any) =>
      cfg.client.readContract({ address: auction, abi: auctionAbi, functionName }) as Promise<any>;
    const [want, receiver, tokens]: [Address, Address, Address[]] = await Promise.all([
      read("want"),
      read("receiver"),
      read("getAllEnabledAuctions"),
    ]);
    for (const token of tokens) {
      try {
        results.push({ auction, token, ...(await processToken(cfg, auction, want, receiver, token)) });
      } catch (e) {
        results.push({ auction, token, action: "error", reason: (e as Error).message });
      }
    }
  }
  return results;
}

if (import.meta.main ?? process.argv[1]?.endsWith("poster.ts")) {
  const auctions = (process.env.AUCTIONS ?? "").split(",").filter(Boolean).map((a) => getAddress(a.trim()));
  if (auctions.length === 0) throw new Error("AUCTIONS is empty");
  const results = await runOnce({
    client: createPublicClient({ chain: base, transport: http(process.env.RPC_URL || undefined) }) as PublicClient,
    auctions,
    slippageBps: BigInt(process.env.SLIPPAGE_BPS ?? "50"),
    ttlSeconds: BigInt(process.env.ORDER_TTL ?? "1800"),
    dryRun: process.env.DRY_RUN === "1",
  });
  for (const r of results) console.log(JSON.stringify(r));
  if (results.some((r) => r.action === "error")) process.exit(1);
}
