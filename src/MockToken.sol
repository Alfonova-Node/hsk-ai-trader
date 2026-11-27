// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title Testnet mock tokens for the AI trading agent environment (chain 133)
contract MockToken is ERC20 {
    uint8 private _dec;
    address public minter;

    constructor(string memory name_, string memory sym_, uint8 dec_) ERC20(name_, sym_) {
        _dec = dec_;
        minter = msg.sender;
    }

    function decimals() public view override returns (uint8) {
        return _dec;
    }

    function mint(address to, uint256 amt) external {
        require(msg.sender == minter, "only minter");
        _mint(to, amt);
    }
}
