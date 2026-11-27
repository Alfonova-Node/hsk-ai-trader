#!/usr/bin/env python3
"""
AevumTrader — AI Agent Trading bot for HSK Chain (Track 1, HSK Chain Horizon Hackathon Seoul)

Autonomous trading agent operating on an HSKSwap-style DEX:
  - Strategy engine: momentum + mean-reversion hybrid on live pool prices
  - Risk control: hard stop-loss / take-profit / daily loss limit enforced ON-CHAIN
    (the TradingAgent contract refuses any trade that violates policy, even if the AI tries)
  - Chat interface: natural-language command shell

Usage:
  python3 agent/aevum_trader.py chat      # interactive chat shell
  python3 agent/aevum_trader.py run       # autonomous loop (N iterations)
  python3 agent/aevum_trader.py market    # run the market simulator (price oracle)
"""
import json
import os
import random
import sys
import time
from datetime import datetime, timezone

from web3 import Web3
from eth_account import Account

# ---------------------------------------------------------------- config
RPC = os.environ.get("HSK_RPC", "https://testnet.hsk.xyz")
CHAIN_ID = 133

ADDR_FILE = os.environ.get("ADDR_FILE", "/root/hsk-ai-trader/deployed.json")
with open(ADDR_FILE) as f:
    D = json.load(f)

POOL = Web3.to_checksum_address(D["pool"])
AGENT_C = Web3.to_checksum_address(D["agent"])
TWHSK = Web3.to_checksum_address(D["twhsk"])
TUSDT = Web3.to_checksum_address(D["tusdt"])

w3 = Web3(Web3.HTTPProvider(RPC))

OWNER_KEY = os.environ["OWNER_KEY"]
AGENT_KEY = os.environ["AGENT_KEY"]
owner_acct = Account.from_key(OWNER_KEY)
agent_acct = Account.from_key(AGENT_KEY)

# minimal ABI fragments
ERC20_ABI = json.loads("""
[{"name":"balanceOf","type":"function","stateMutability":"view","inputs":[{"name":"","type":"address"}],"outputs":[{"name":"","type":"uint256"}]},
 {"name":"approve","type":"function","stateMutability":"nonpayable","inputs":[{"name":"","type":"address"},{"name":"","type":"uint256"}],"outputs":[{"name":"","type":"bool"}]},
 {"name":"decimals","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint8"}]},
 {"name":"mint","type":"function","stateMutability":"nonpayable","inputs":[{"name":"to","type":"address"},{"name":"amt","type":"uint256"}],"outputs":[]}]
""")
POOL_ABI = json.loads("""
[{"name":"spotPrice","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint256"}]},
 {"name":"setPrice","type":"function","stateMutability":"nonpayable","inputs":[{"name":"p","type":"uint256"}],"outputs":[]},
 {"name":"getReserves","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint112"},{"name":"","type":"uint112"}]}]
""")
AGENT_ABI = json.loads("""
[{"name":"openLong","type":"function","stateMutability":"nonpayable","inputs":[{"name":"sizeB","type":"uint256"},{"name":"minAOut","type":"uint256"}],"outputs":[]},
 {"name":"closePosition","type":"function","stateMutability":"nonpayable","inputs":[{"name":"reason","type":"string"}],"outputs":[]},
 {"name":"riskCheck","type":"function","stateMutability":"nonpayable","inputs":[],"outputs":[]},
 {"name":"inPosition","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"bool"}]},
 {"name":"entryPrice","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint256"}]},
 {"name":"accountValueB","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"int256"}]},
 {"name":"realizedPnlB","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"int256"}]},
 {"name":"tradeCount","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint256"}]},
 {"name":"spotPrice","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint256"}]},
 {"name":"maxTradeSizeB","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint256"}]},
 {"name":"stopLossBps","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint256"}]},
 {"name":"takeProfitBps","type":"function","stateMutability":"view","inputs":[],"outputs":[{"name":"","type":"uint256"}]}]
""")

pool = w3.eth.contract(address=POOL, abi=POOL_ABI)
agent_c = w3.eth.contract(address=AGENT_C, abi=AGENT_ABI)
tusdt = w3.eth.contract(address=TUSDT, abi=ERC20_ABI)
twhsk = w3.eth.contract(address=TWHSK, abi=ERC20_ABI)

Q = 10 ** 18  # tUSDT decimals (18, aligned with tWHSK)
E18 = 10 ** 18

# ---------------------------------------------------------------- helpers
def send(fn, key, label=""):
    acct = Account.from_key(key)
    tx = fn.build_transaction({
        "from": acct.address,
        "nonce": w3.eth.get_transaction_count(acct.address),
        "gas": 600_000,
        "gasPrice": w3.eth.gas_price,
        "chainId": CHAIN_ID,
    })
    signed = acct.sign_transaction(tx)
    h = w3.eth.send_raw_transaction(signed.raw_transaction)
    rc = w3.eth.wait_for_transaction_receipt(h, timeout=120)
    if rc.status != 1:
        raise RuntimeError(f"{label} reverted: {h.hex()}")
    return h.hex()

def price_now():
    return pool.functions.spotPrice().call() / E18   # tUSDT per tWHSK

def account_value():
    return agent_c.functions.accountValueB().call() / Q

def status_line():
    inpos = agent_c.functions.inPosition().call()
    px = price_now()
    val = account_value()
    pnl = agent_c.functions.realizedPnlB().call() / Q
    s = f"px={px:.5f} value={val:,.2f} tUSDT realizedPnL={pnl:+,.2f} trades={agent_c.functions.tradeCount().call()}"
    if inpos:
        entry = agent_c.functions.entryPrice().call() / E18
        s += f" | LONG open entry={entry:.5f} ({(px/entry-1)*100:+.2f}%)"
    return s

# ---------------------------------------------------------------- strategy
class Strategy:
    """Momentum + mean-reversion hybrid over a rolling price window."""
    def __init__(self, window=8, momentum_bps=15, revert_bps=60):
        self.window = window
        self.momentum_bps = momentum_bps
        self.revert_bps = revert_bps
        self.history = []

    def observe(self, px):
        self.history.append(px)
        if len(self.history) > self.window:
            self.history.pop(0)

    def signal(self):
        if len(self.history) < self.window:
            return "hold"
        h = self.history
        ma = sum(h) / len(h)
        px = h[-1]
        dev_bps = (px / ma - 1) * 10_000
        slope_bps = (h[-1] / h[-2] - 1) * 10_000
        # momentum: strong sustained move up -> ride it
        if dev_bps > self.momentum_bps and slope_bps > 0:
            return "buy"
        # mean-reversion: sharp dip below mean -> buy the dip
        if dev_bps < -self.revert_bps:
            return "buy"
        # exit: price stretched above mean after a run -> take profit
        if dev_bps > self.revert_bps and slope_bps < 0:
            return "sell"
        return "hold"

# ---------------------------------------------------------------- market simulator (operator side)
def market_step(state):
    """Random-walk with drift + rare crash/rally, pushes price on-chain."""
    px = state["px"]
    drift = state.get("drift", 0.0)
    shock = random.random()
    if shock < 0.02:                      # 2% chance of a crash
        px *= random.uniform(0.90, 0.96)
        state["drift"] = -0.002
    elif shock < 0.04:                    # 2% chance of a rally burst
        px *= random.uniform(1.04, 1.10)
        state["drift"] = 0.003
    else:
        px *= 1 + random.gauss(drift, 0.006)
    state["px"] = max(0.05, px)
    send(pool.functions.setPrice(int(state["px"] * E18)), OWNER_KEY, "setPrice")
    return state["px"]

# ---------------------------------------------------------------- actions
def do_buy(size_usdt=None):
    if agent_c.functions.inPosition().call():
        return "already in position — close first"
    maxt = agent_c.functions.maxTradeSizeB().call()
    bal = tusdt.functions.balanceOf(AGENT_C).call()
    size = int(min(size_usdt or maxt / Q, maxt / Q, bal / Q) * Q)
    if size <= 0:
        return "insufficient quote balance"
    # exact constant-product expectation (incl. impact), guard 0.5%
    ra, rb = pool.functions.getReserves().call()
    amt_after_fee = size * 9_995 // 10_000
    expected_a = amt_after_fee * ra // (rb + amt_after_fee)
    h = send(agent_c.functions.openLong(size, expected_a * 995 // 1000), AGENT_KEY, "openLong")
    return f"BUY executed tx={h[:18]}… size={size/Q:,.0f} tUSDT"

def do_sell(reason="ai-exit"):
    if not agent_c.functions.inPosition().call():
        return "no open position"
    h = send(agent_c.functions.closePosition(reason), AGENT_KEY, "close")
    pnl = agent_c.functions.realizedPnlB().call() / Q
    return f"SELL executed tx={h[:18]}… reason={reason} realizedPnL={pnl:+,.2f} tUSDT"

def do_riskcheck():
    send(agent_c.functions.riskCheck(), AGENT_KEY, "riskCheck")
    return "risk check executed (on-chain stop-loss/TP enforced)"

# ---------------------------------------------------------------- chat interface
HELP = """commands:
  status                  — portfolio, price, position, PnL
  buy [amount]            — open long (amount in tUSDT, default = max trade size)
  sell [reason]           — close position
  risk                    — run on-chain risk check (stop-loss / take-profit)
  price                   — current pool price
  policy                  — show risk policy
  run [n]                 — autonomous n iterations (market sim + strategy)
  help                    — this text
  quit"""

def chat():
    strat = Strategy()
    print("AevumTrader AI Agent — HSK Chain Testnet (133)")
    print("Type 'help' for commands.\n")
    while True:
        try:
            raw = input("you> ").strip()
        except (EOFError, KeyboardInterrupt):
            print("\nbye")
            break
        if not raw:
            continue
        parts = raw.split()
        cmd = parts[0].lower()
        try:
            if cmd in ("quit", "exit"):
                print(status_line()); break
            elif cmd == "help":
                print(HELP)
            elif cmd == "status":
                print("  " + status_line())
            elif cmd == "price":
                print(f"  tWHSK = {price_now():.5f} tUSDT")
            elif cmd == "policy":
                print(f"  maxTrade={agent_c.functions.maxTradeSizeB().call()/Q:,.0f} "
                      f"stopLoss={agent_c.functions.stopLossBps().call()/100}% "
                      f"takeProfit={agent_c.functions.takeProfitBps().call()/100}%")
            elif cmd == "buy":
                amt = float(parts[1]) if len(parts) > 1 else None
                print("  " + do_buy(amt))
            elif cmd == "sell":
                reason = parts[1] if len(parts) > 1 else "manual"
                print("  " + do_sell(reason))
            elif cmd == "risk":
                print("  " + do_riskcheck())
            elif cmd == "run":
                n = int(parts[1]) if len(parts) > 1 else 12
                print(autonomous(n))
            else:
                print("  unknown command — 'help'")
        except Exception as e:
            print(f"  error: {e}")

def autonomous(n=12, start_px=1.0):
    strat = Strategy()
    state = {"px": price_now()}
    log = [f"autonomous run: {n} iterations @ {datetime.now(timezone.utc).isoformat()}"]
    for i in range(n):
        px = market_step(state)
        strat.observe(px)
        sig = strat.signal()
        # always let the on-chain guard run first
        send(agent_c.functions.riskCheck(), AGENT_KEY, "riskCheck")
        if not agent_c.functions.inPosition().call():
            if sig == "buy":
                msg = do_buy()
                log.append(f"[{i:02d}] px={px:.5f} signal={sig} -> {msg}")
            else:
                log.append(f"[{i:02d}] px={px:.5f} signal={sig} -> flat")
        else:
            entry = agent_c.functions.entryPrice().call() / E18
            move = (px / entry - 1) * 10_000
            if sig == "sell" or move > 900:
                do_sell("ai-exit")
                log.append(f"[{i:02d}] px={px:.5f} signal={sig} -> SELL ({move:+.0f}bps vs entry)")
            else:
                log.append(f"[{i:02d}] px={px:.5f} signal={sig} -> hold ({move:+.0f}bps)")
        time.sleep(1)
    log.append("final: " + status_line())
    return "\n".join(log)

if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "chat"
    if mode == "chat":
        chat()
    elif mode == "run":
        print(autonomous(int(sys.argv[2]) if len(sys.argv) > 2 else 12))
    elif mode == "status":
        print(status_line())
    else:
        print(HELP)
