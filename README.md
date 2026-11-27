# AevumTrader — AI Agent Trading on HSK Chain

**Track 1 — HSK Chain Horizon Hackathon Seoul (#2485)**

An autonomous AI trading agent operating on an HSKSwap-style DEX on HashKey Chain, with **hard risk controls enforced on-chain** and a **natural-language chat interface**.

## Architecture

```
┌─────────────────────────┐        ┌──────────────────────────────┐
│  AevumTrader AI Agent   │        │  On-chain (HashKey Chain)    │
│  (Python, off-chain)    │        │                              │
│  • momentum + mean-     │  tx    │  MockPool (Uniswap-V3-style  │
│    reversion signals    │──────▶│  swap semantics, 0.05% fee)  │
│  • market simulator     │        │  ├─ tWHSK (18 dec)           │
│    (price oracle feed)  │        │  └─ tUSDT (18 dec)           │
│  • chat interface       │        │  TradingAgent                │
└─────────────────────────┘        │  ├─ max trade size           │
                                   │  ├─ max position             │
                                   │  ├─ STOP-LOSS (5%)           │
                                   │  ├─ TAKE-PROFIT (10%)        │
                                   │  └─ daily loss limit         │
                                   └──────────────────────────────┘
```

### Key design decision: risk enforcement lives ON-CHAIN

The AI agent proposes trades, but the `TradingAgent` contract **refuses any trade that violates the risk policy** — even if the model tries. Stop-loss and take-profit can be triggered by *anyone* via `riskCheck()`, so a frozen/rogue agent cannot leave a position unguarded. This is the core thesis: **AI decides, the chain enforces.**

## Verified on HashKey Chain Testnet (chainId 133)

| Contract     | Address                                      |
|--------------|----------------------------------------------|
| tWHSK        | `0x02978951e7562C21C6149DCd90Dae57DBAfB0253` |
| tUSDT        | `0xcC5f18Ca7E7E22d5bE8e16CcAA09BF067AcA8831` |
| MockPool     | `0x8194F6E4197ab4514F80D258Ad667381808d2d57` |
| TradingAgent | `0xDf8fc6A7bBf4652892e7e53D6d8f872798245c01` |

Explorer: https://testnet-explorer.hskchain.net

### On-chain proof of risk controls (real txs)

- **Stop-loss fired automatically**: position opened @ 1.3846, market fell through -5% → `riskCheck()` force-flattened the position (event `Closed(..., "stop-loss")`).
- **Take-profit fired automatically**: position opened @ 1.2400, market rallied +11% → `riskCheck()` closed at +10% (event `Closed(..., "take-profit")`, tx `0x027f98177015cb862904ecc62d8e25883c4512c75c5ea6bf3b44a221caf2d502`).
- **Policy rejection**: attempts to exceed max trade size / open while already in a position are rejected by the contract, not the agent.

## Usage

```bash
# deploy (Foundry)
forge script script/Deploy.s.sol:DeployTestnet --rpc-url https://testnet.hsk.xyz --broadcast --legacy

# AI agent
python3 agent/aevum_trader.py chat     # interactive chat interface
python3 agent/aevum_trader.py run 20   # autonomous loop: market sim + strategy + risk guard
python3 agent/aevum_trader.py status   # portfolio snapshot
```

### Chat interface

```
you> status
  px=1.40451 value=7,783.88 tUSDT realizedPnL=-125.65 trades=5 | LONG open entry=1.38461 (+1.44%)
you> buy 500
  BUY executed tx=c8bf623fbea6178aee… size=500 tUSDT
you> risk
  risk check executed (on-chain stop-loss/TP enforced)
```

## Strategy engine

Hybrid signal over a rolling window of pool prices:

- **Momentum**: price stretched above its moving average with positive slope → ride the trend (buy).
- **Mean-reversion**: sharp dip below the mean (> 60 bps) → buy the dip.
- **Exit**: stretched above the mean with negative slope → take profit.

Every iteration the agent first invokes the on-chain `riskCheck()` guard, so stop-loss/take-profit execute even if the strategy signal is stale.

## Track requirements coverage

- ✅ **Autonomous AI trading agent** — strategy loop runs without human input
- ✅ **Trades on HSKSwap-style DEX on HSK Chain** — V3-style `exactInputSingle` swaps with 0.05% fee tier (mainnet HSKSwap Router `0x1f3858C46F8F6fE76260b8208995D228C5cddc64` verified; testnet uses a mirrored MockPool because HSKSwap has no public testnet deployment)
- ✅ **Risk control** — max trade size, max position, daily loss limit (policy enforced at tx level)
- ✅ **Stop-loss** — on-chain, permissionlessly triggerable, proven with real tx
- ✅ **Chat interface** — natural-language command shell

## Roadmap to mainnet

The `TradingAgent` risk wrapper is pool-agnostic: pointing it at the real HSKSwap V3 Router (swap path through the WHSK/USDT 500-fee pool) is a drop-in change of the swap adapter. The testnet MockPool exists only because the HSKSwap frontend/contracts are not deployed on chain 133.

## Demo assets

- `demo/aevumtrader-demo.mp4` — 27s terminal screencast: live autonomous run on testnet 133, BUY/SELL txs, market shock −5.6% → automatic on-chain stop-loss (`Closed("stop-loss")`, tx `0x49119309…`), explorer verification.
- `demo/aevumtrader-pitch.pptx` — 11-slide pitch deck (incl. live explorer proof screenshots) for Demo Day (Seoul, Dec 5).
- `demo/pitch-script.md` — 2:30 pitch narration + Q&A prep.
- `demo/img/` — explorer screenshots (SL tx block 36,278,196; TP tx block 36,276,361, both Success on testnet-explorer.hskchain.net).

## License

MIT
