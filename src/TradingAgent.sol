// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MockPool} from "./MockPool.sol";
import {MockToken} from "./MockToken.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title AI Trading Agent — on-chain strategy executor with hard risk controls
/// @notice The off-chain AI agent (EOA `agent`) proposes trades; this contract
///         enforces the risk policy no matter what the agent tries:
///           - max position size (per trade and cumulative)
///           - hard stop-loss (auto-flat when drawdown breaches)
///           - take-profit
///         The OWNER is the human; the AGENT is the AI. Owner can override.
contract TradingAgent is Ownable {
    MockPool public pool;
    MockToken public tokenA; // tWHSK
    MockToken public tokenB; // tUSDT (quote)

    address public agent; // AI executor EOA

    // ---- risk policy ----
    uint256 public maxTradeSizeB;   // max tokenB (quote) per single trade
    uint256 public maxPositionB;    // max cumulative tokenB-equivalent exposure
    uint256 public stopLossBps;     // drawdown from entry that triggers force-flat (bps)
    uint256 public takeProfitBps;   // gain that triggers force-flat (bps)
    uint256 public dailyLossLimitB; // max realized loss per UTC day (quote units)

    // ---- state ----
    bool public inPosition;         // currently holding tokenA?
    uint256 public entryPrice;      // tokenB per tokenA (1e18) at entry
    uint256 public positionA;       // tokenA held
    int256  public realizedPnlB;    // cumulative realized PnL in quote units
    uint256 public dayStartLoss;    // loss accrued today
    uint256 public lastTradeDay;
    uint256 public tradeCount;

    event AgentSet(address indexed agent);
    event PolicySet(uint256 maxTrade, uint256 maxPos, uint256 sl, uint256 tp, uint256 daily);
    event Opened(uint256 price, uint256 sizeB, uint256 sizeA);
    event Closed(uint256 price, int256 pnlB, string reason);
    event Rejected(string reason);

    error NotAgent();
    error NoPosition();
    error AlreadyInPosition();

    modifier onlyAgent() {
        if (msg.sender != agent && msg.sender != owner()) revert NotAgent();
        _;
    }

    constructor(
        address pool_,
        address tokenA_,
        address tokenB_,
        address initialOwner_
    ) Ownable(initialOwner_) {
        pool = MockPool(pool_);
        tokenA = MockToken(tokenA_);
        tokenB = MockToken(tokenB_);
    }

    // ---------- config ----------

    function setAgent(address a) external onlyOwner {
        agent = a;
        emit AgentSet(a);
    }

    function setPolicy(
        uint256 maxTradeSizeB_,
        uint256 maxPositionB_,
        uint256 stopLossBps_,
        uint256 takeProfitBps_,
        uint256 dailyLossLimitB_
    ) external onlyOwner {
        maxTradeSizeB = maxTradeSizeB_;
        maxPositionB = maxPositionB_;
        stopLossBps = stopLossBps_;
        takeProfitBps = takeProfitBps_;
        dailyLossLimitB = dailyLossLimitB_;
        emit PolicySet(maxTradeSizeB_, maxPositionB_, stopLossBps_, takeProfitBps_, dailyLossLimitB_);
    }

    // ---------- views ----------

    function spotPrice() external view returns (uint256) {
        return pool.spotPrice();
    }

    function unrealizedPnlB() public view returns (int256) {
        if (!inPosition) return 0;
        uint256 px = pool.spotPrice();
        // pnl = positionA * (px - entry) / 1e18
        int256 diff = int256(px) - int256(entryPrice);
        return (diff * int256(positionA)) / int256(1e18);
    }

    function accountValueB() external view returns (int256) {
        int256 pnl = this.unrealizedPnlB();
        return int256(tokenB.balanceOf(address(this))) + pnl + realizedPnlB;
    }

    // ---------- trading ----------

    /// @notice AI agent opens a long position in tokenA using quote tokenB.
    /// @param sizeB quote amount to spend. Enforced against policy.
    function openLong(uint256 sizeB, uint256 minAOut) external onlyAgent {
        if (inPosition) revert AlreadyInPosition();
        if (sizeB == 0) {
            emit Rejected("zero size");
            return;
        }
        if (sizeB > maxTradeSizeB) {
            emit Rejected("exceeds max trade size");
            return;
        }
        if (_dayLossExceeded()) {
            emit Rejected("daily loss limit hit");
            return;
        }
        if (sizeB > maxPositionB) {
            emit Rejected("exceeds max position");
            return;
        }

        tokenB.approve(address(pool), sizeB);
        uint256 gotA = pool.swap(false, sizeB, minAOut, address(this));
        require(gotA > 0, "swap failed");

        inPosition = true;
        entryPrice = pool.spotPrice();
        positionA = gotA;
        tradeCount++;
        emit Opened(entryPrice, sizeB, gotA);
    }

    /// @notice Close the position back to quote. Anyone may trigger the
    ///         stop-loss/take-profit flat; the policy decides the outcome.
    function closePosition(string calldata reason) external onlyAgent {
        if (!inPosition) revert NoPosition();
        _flat(reason);
    }

    /// @notice Risk guard anyone can call: force-flat when stop-loss or
    ///         take-profit is breached. Decentralized enforcement.
    function riskCheck() external {
        if (!inPosition) return;
        int256 pnl = this.unrealizedPnlB();
        uint256 entry = entryPrice;

        bool slHit = pnl < 0 && uint256(-pnl) * 10_000 >= stopLossBps * _positionCostB();
        bool tpHit = pnl > 0 && uint256(pnl) * 10_000 >= takeProfitBps * _positionCostB();
        if (slHit) {
            _flat("stop-loss");
        } else if (tpHit) {
            _flat("take-profit");
        } else {
            // no-op; entry price unchanged
            entry = entry;
        }
    }

    function _positionCostB() internal view returns (uint256) {
        // quote spent ≈ positionA valued back at entry price
        return (positionA * entryPrice) / 1e18;
    }

    function _dayLossExceeded() internal view returns (bool) {
        uint256 today = block.timestamp / 1 days;
        if (today != lastTradeDay) return false;
        return dayStartLoss >= dailyLossLimitB;
    }

    function _flat(string memory reason) internal {
        uint256 px = pool.spotPrice();
        // sell all tokenA back to tokenB
        tokenA.approve(address(pool), positionA);
        pool.swap(true, positionA, 0, address(this));

        // realized pnl vs entry
        int256 pnl = (int256(px) - int256(entryPrice)) * int256(positionA) / int256(1e18);
        realizedPnlB += pnl;
        if (pnl < 0) {
            uint256 today = block.timestamp / 1 days;
            if (today != lastTradeDay) {
                lastTradeDay = today;
                dayStartLoss = 0;
            }
            dayStartLoss += uint256(-pnl);
        }

        inPosition = false;
        positionA = 0;
        entryPrice = 0;
        tradeCount++;
        emit Closed(px, pnl, reason);
    }
}
