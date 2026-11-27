// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MockToken} from "./MockToken.sol";

/// @notice Minimal constant-product pool mirroring HSKSwap V3 swap semantics
///         (exactInputSingle with fee) for HashKey Chain Testnet (133).
///         Price is driven by an operator-set oracle so the AI agent can be
///         tested against realistic market moves (rallies, crashes).
contract MockPool {
    MockToken public immutable tokenA; // tWHSK (18 dec)
    MockToken public immutable tokenB; // tUSDT (6 dec)
    uint24 public immutable feeBps;    // swap fee in basis points
    address public operator;

    uint112 public reserveA;
    uint112 public reserveB;

    event Swap(address indexed trader, bool aToB, uint256 amountIn, uint256 amountOut);
    event PriceSet(uint256 priceBPerA); // how many tokenB per 1 tokenA (1e18)

    error OnlyOperator();

    modifier onlyOperator() {
        if (msg.sender != operator) revert OnlyOperator();
        _;
    }

    constructor(address a_, address b_, uint24 feeBps_) {
        tokenA = MockToken(a_);
        tokenB = MockToken(b_);
        feeBps = feeBps_;
        operator = msg.sender;
    }

    function setOperator(address op) external onlyOperator {
        operator = op;
    }

    /// @notice Seed / rebalance pool reserves. Operator-only.
    function seed(uint256 amtA, uint256 amtB) external onlyOperator {
        reserveA = uint112(amtA);
        reserveB = uint112(amtB);
    }

    /// @notice Operator injects a new "market" price by rebalancing reserves,
    ///         keeping the other side fixed. priceBPerA is 1e18-scaled.
    function setPrice(uint256 priceBPerA) external onlyOperator {
        require(reserveB > 0, "no liquidity");
        // reserveA = reserveB * 1e18 / price
        uint256 newA = (uint256(reserveB) * 1e18) / priceBPerA;
        reserveA = uint112(newA);
        emit PriceSet(priceBPerA);
    }

    /// @notice Spot price: tokenB per 1 tokenA, 1e18-scaled.
    function spotPrice() public view returns (uint256) {
        if (reserveA == 0) return 0;
        return (uint256(reserveB) * 1e18) / reserveA;
    }

    /// @notice Uniswap-V3-style exactInputSingle: swap tokenA->tokenB or B->A.
    function swap(bool aToB, uint256 amountIn, uint256 minOut, address recipient)
        external
        returns (uint256 amountOut)
    {
        require(amountIn > 0, "zero in");
        uint256 amountInAfterFee = (amountIn * (10_000 - feeBps)) / 10_000;

        uint256 rIn;
        uint256 rOut;
        if (aToB) {
            rIn = reserveA;
            rOut = reserveB;
        } else {
            rIn = reserveB;
            rOut = reserveA;
        }
        require(rIn > 0 && rOut > 0, "no liquidity");

        // constant product with fee
        uint256 numerator = amountInAfterFee * rOut;
        amountOut = numerator / (rIn + amountInAfterFee);
        require(amountOut >= minOut, "slippage");

        if (aToB) {
            reserveA += uint112(amountIn);
            reserveB -= uint112(amountOut);
            tokenA.transferFrom(msg.sender, address(this), amountIn);
            tokenB.transfer(recipient, amountOut);
        } else {
            reserveB += uint112(amountIn);
            reserveA -= uint112(amountOut);
            tokenB.transferFrom(msg.sender, address(this), amountIn);
            tokenA.transfer(recipient, amountOut);
        }

        emit Swap(msg.sender, aToB, amountIn, amountOut);
    }

    function getReserves() external view returns (uint112, uint112) {
        return (reserveA, reserveB);
    }
}
