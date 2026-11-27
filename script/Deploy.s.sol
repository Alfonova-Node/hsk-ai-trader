// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {MockToken} from "../src/MockToken.sol";
import {MockPool} from "../src/MockPool.sol";
import {TradingAgent} from "../src/TradingAgent.sol";

contract DeployTestnet is Script {
    function run() external {
        uint256 ownerPk = vm.envUint("OWNER_KEY");
        uint256 agentPk = vm.envUint("AGENT_KEY");
        address agentAddr = vm.addr(agentPk);

        vm.startBroadcast(ownerPk);
        MockToken twhsk = new MockToken("Test WHSK", "tWHSK", 18);
        MockToken tusdt = new MockToken("Test USDT", "tUSDT", 18);
        MockPool pool = new MockPool(address(twhsk), address(tusdt), 5); // 0.05% fee, HSKSwap 500-tier
        TradingAgent agent = new TradingAgent(
            address(pool), address(twhsk), address(tusdt), vm.addr(ownerPk)
        );

        // mint + seed market
        twhsk.mint(vm.addr(ownerPk), 1_000_000e18);
        tusdt.mint(vm.addr(ownerPk), 100_000e18);
        twhsk.transfer(address(pool), 50_000e18);   // tokenA side
        tusdt.transfer(address(pool), 50_000e18);   // quote side
        pool.seed(50_000e18, 50_000e18);            // register reserves -> spot 1.0

        // agent trading capital + authorization
        tusdt.transfer(address(agent), 10_000e18);
        agent.setAgent(agentAddr);
        agent.setPolicy(
            2_000e18,      // max trade size: 2,000 tUSDT
            5_000e18,      // max position: 5,000 tUSDT
            500,          // stop-loss: 5%
            1_000,        // take-profit: 10%
            1_500e18       // daily loss limit: 1,500 tUSDT
        );
        vm.stopBroadcast();

        console.log("tWHSK:", address(twhsk));
        console.log("tUSDT:", address(tusdt));
        console.log("Pool :", address(pool));
        console.log("Agent:", address(agent));
    }
}
