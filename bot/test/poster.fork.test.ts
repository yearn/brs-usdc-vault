import { spawn } from "node:child_process";
import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import {
  createPublicClient,
  createTestClient,
  createWalletClient,
  http,
  parseAbi,
  parseEther,
  type Address,
  type PublicClient,
} from "viem";
import { base } from "viem/chains";
import { runOnce } from "../src/poster.ts";

const RPC = process.env.BASE_RPC_URL;
const PORT = 8547;
const URL = `http://127.0.0.1:${PORT}`;

const FACTORY: Address = "0x55B3830B4D85e6868c73f00A2e857e9AdbF89568";
const BRS: Address = "0x0000006238e3C7797Ae71827da303560bae1B125";
const AERO: Address = "0x3f5bf3edac59d650d8fdf9657a71f2f904a3a4ee";
const AERO_WHALE: Address = "0xD84D4C6cF3DaCfe46847b633553A7eC667328A25";
const GOV: Address = "0x000000000000000000000000000000000000bEEF";

const abi = parseAbi([
  "function createNewAuction(address,address,address,uint256) returns (address)",
  "function enable(address)",
  "function kick(address) returns (uint256)",
  "function transfer(address,uint256) returns (bool)",
]);

let anvil: ReturnType<typeof spawn> | undefined;

before(async () => {
  if (!RPC) return;
  anvil = spawn("anvil", ["--fork-url", RPC, "--port", String(PORT), "--silent"], { stdio: "ignore" });
  for (let i = 0; i < 100; i++) {
    try {
      await createPublicClient({ transport: http(URL) }).getChainId();
      return;
    } catch {
      await new Promise((r) => setTimeout(r, 200));
    }
  }
  throw new Error("anvil did not start");
});

after(() => anvil?.kill());

async function setupAuction(startingPrice: bigint, receiver: Address) {
  const pub = createPublicClient({ chain: base, transport: http(URL) }) as PublicClient;
  const testClient = createTestClient({ chain: base, mode: "anvil", transport: http(URL) });
  const wallet = createWalletClient({ chain: base, transport: http(URL) });
  const send = async (account: Address, address: Address, functionName: any, args: any[]) => {
    await testClient.impersonateAccount({ address: account });
    await testClient.setBalance({ address: account, value: parseEther("1") });
    const { result, request } = await pub.simulateContract({ account, address, abi, functionName, args });
    await pub.waitForTransactionReceipt({ hash: await wallet.writeContract(request as any) });
    return result as any;
  };

  const auction: Address = await send(GOV, FACTORY, "createNewAuction", [BRS, receiver, GOV, startingPrice]);
  await send(GOV, auction, "enable", [AERO]);
  await send(AERO_WHALE, AERO, "transfer", [auction, parseEther("50")]);
  await send(GOV, auction, "kick", [AERO]);
  return { pub, auction };
}

test("builds an order the auction accepts as its EIP-1271 signature", { skip: !RPC }, async () => {
  const { pub, auction } = await setupAuction(parseEther("50"), "0x000000000000000000000000000000000000cafE");

  const [r] = await runOnce({ client: pub, auctions: [auction], slippageBps: 50n, ttlSeconds: 1800n, dryRun: true });

  assert.equal(r.action, "validated", r.reason);
  assert.equal(r.sellAmount, parseEther("50").toString());
  assert.ok(BigInt(r.buyAmount!) >= BigInt(r.minBuyAmount!));
  assert.ok(BigInt(r.buyAmount!) <= BigInt(r.quoteBuyAmount!));
});

test("waits while the auction price is above market", { skip: !RPC }, async () => {
  const { pub, auction } = await setupAuction(parseEther("5000"), "0x000000000000000000000000000000000000dEaD");

  const [r] = await runOnce({ client: pub, auctions: [auction], slippageBps: 50n, ttlSeconds: 1800n, dryRun: true });

  assert.equal(r.action, "skipped");
  assert.equal(r.reason, "auction price above market");
});
