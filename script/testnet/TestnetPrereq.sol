// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.30;

/// Stand-ins for what Robinhood Chain provides in production. USDG is pinned on
/// chain 4663 and does not exist on the testnet, and the admin role has to be a
/// contract, so a rehearsal needs both before Deploy can run.
contract TestnetUsd {
    string public constant name = "Testnet USDG";
    string public constant symbol = "tUSDG";
    uint8 public constant decimals = 6;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 approved = allowance[from][msg.sender];
        if (approved != type(uint256).max) allowance[from][msg.sender] = approved - amount;
        _move(from, to, amount);
        return true;
    }

    function _move(address from, address to, uint256 amount) private {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}

/// The rehearsal's stand-in for the production multisig. It only has to hold a
/// role and be able to call through, so the owner drives it directly.
contract StubSafe {
    address public immutable owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function call(address target, bytes calldata data) external returns (bytes memory) {
        require(msg.sender == owner, "not owner");
        (bool ok, bytes memory out) = target.call(data);
        require(ok, "call failed");
        return out;
    }
}
