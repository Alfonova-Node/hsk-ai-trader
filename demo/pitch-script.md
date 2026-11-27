# AevumTrader — Pitch Narration (Demo Day, Seoul · 5 Des 2026)

> Durasi target: 2 menit 30 detik (~380 kata, tempo santai).
> Angka & tx hash di bawah semuanya real dari testnet 133 — kalau ditanya, tunjuk slide proof.

---

## SCRIPT (2:30)

**[0:00 — Hook, 15 detik]**

"Imagine an AI trading agent that trades for you around the clock. Now imagine that
agent freezes, gets prompt-injected, or simply has a bug — and your position is left
unguarded while the market crashes. Every AI trading bot today has this problem,
because their risk controls live in the bot's own code. We built the fix."

**[0:15 — Thesis, 20 detik]**

"AevumTrader. One sentence: **AI decides, the chain enforces.** The agent can propose
any trade it wants — but a smart contract on HashKey Chain is the only thing that can
actually execute it. And that contract enforces the risk policy, no matter what the
AI says."

**[0:35 — How it works, 40 detik]**

"Three components. Off-chain, a Python agent runs a momentum and mean-reversion
strategy over live pool prices. It trades through an HSKSwap-style constant-product
pool — tWHSK over tUSDT, with the same 0.05% fee tier as HSKSwap mainnet. And in the
middle sits TradingAgent — our on-chain risk gate.

The policy is set on-chain: max trade size 500 tUSDT, max position 2,000, stop-loss
at minus 5 percent, take-profit at plus 10, and a daily loss limit of 1,500. Try to
trade oversize? The contract reverts. Try to open a second position? Reverted.

And here's the key part: riskCheck is permissionless. Anyone — not just the agent —
can trigger the stop-loss check. So even if the agent freezes or turns rogue, the
position cannot be left unguarded."

**[1:15 — Live proof, 45 detik]**

"This is all proven on HSK testnet, chain 133, with real transactions — twelve trades
so far, every single one policy-checked. [PLAY DEMO VIDEO]

Watch: the agent buys 500 tUSDT on a buy signal — on-chain. Sells into strength,
plus 86 basis points. Re-enters. Then the market shocks, minus 5.6 percent — deeper
than the stop-loss. Nobody touches anything. The position is force-flattened
automatically. Closed, stop-loss, transaction 0x4911… — you can see it live on the
explorer right now: Success, block 36,278,196, the swap from tWHSK back to tUSDT,
executed by the verified TradingAgent contract."

**[2:00 — Mainnet path + close, 30 detik]**

"The mainnet path is already mapped: HSKSwap's Router, Factory, WHSK and USDT are
verified on chain 177 — pointing the agent at the real pool is a drop-in change of
one swap adapter. Next: multi-pair support and agent-to-agent liquidity routing on
HSP.

AI decides. The chain enforces. Thank you — happy to take questions."

---

## Q&A PREP (pertanyaan yang mungkin + jawaban singkat)

**Q: "Kenapa MockPool, bukan HSKSwap asli di testnet?"**
A: HSKSwap belum punya deployment publik di chain 133 — kami cek frontend bundle,
explorer, dan mainnet addresses (semua gagal di testnet). MockPool mirror persis
semantik HSKSwap (constant-product, fee tier 0.05%), dan jalur mainnet pakai
Router/Factory asli yang sudah kami verifikasi on-chain di chain 177.

**Q: "Bagaimana kalau owner contract-nya yang nakal — dia bisa ubah policy?"**
A: Benar, owner bisa setPolicy. Itu by design untuk hackathon (single-operator).
Production path: policy jadi immutable saat deploy, atau digovernance/multisig.
Yang penting: **agent EOA tidak pernah bisa** mengubah policy — hanya owner.
Agent hanya bisa mengusulkan trade dalam batas policy.

**Q: "Daily loss limit-nya bagaimana mekanismenya?"**
A: Kontrak track realizedPnlB kumulatif per hari UTC; kalau loss melewati 1.500
tUSDT, openLong di-revert sampai reset hari berikutnya. Circuit breaker on-chain.

**Q: "Strateginya profitable?"**
A: Testnet PnL saat ini minus 208 tUSDT — dominated by price impact dari run
pertama (trade size besar terhadap pool 50k). Itu justru bukti SL bekerja:
loss ter-capping di -5% per posisi, bukan runaway. Strategi bisa di-tune;
risk layer-nya adalah kontribusi utama kami.

**Q: "Kenapa stop-loss permissionless? Bukan itu bisa di-grief orang?"**
A: riskCheck hanya force-flat posisi yang SUDAH melanggar policy — dia tidak bisa
menutup posisi yang sehat. Jadi tidak ada griefing vector; yang bisa dilakukan
orang luar hanya mengeksekusi proteksi yang memang harus dieksekusi.

**Q: "Oracle-nya?"**
A: Di testnet, operator-set price di MockPool (setPrice). Mainnet path: harga
langsung dari pool reserves HSKSwap (TWAP), tidak ada trusted oracle tambahan.

**Q: "Kenapa bukan Uniswap V3 persis?"**
A: Fee-tier & semantics kami mirror HSKSwap; integration point-nya satu fungsi
swap adapter. V3 concentrated liquidity bisa di-drop-in nanti.
