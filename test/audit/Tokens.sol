// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {LoanMarketPlace} from "target/LoanMarketPlace.sol";

/// A plain ERC20: a failed transfer reverts, a good one returns true.
contract Token {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) public virtual returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) public virtual returns (bool) {
        if (from != msg.sender) allowance[from][msg.sender] -= amount; // like WETH: your own tokens need no approval
        _move(from, to, amount);
        return true;
    }

    function _move(address from, address to, uint256 amount) internal virtual {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}

/// Like ZRX and BAT: a failed transfer returns false instead of reverting.
contract ReturnsFalseToken is Token {
    function transfer(address to, uint256 amount) public override returns (bool) {
        if (balanceOf[msg.sender] < amount) return false;
        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (balanceOf[from] < amount || allowance[from][msg.sender] < amount) return false;
        return super.transferFrom(from, to, amount);
    }
}

/// Like BNB: transferFrom returns true, but transfer returns no data at all.
contract BnbStyleToken is Token {
    function transfer(address to, uint256 amount) public override returns (bool) {
        super.transfer(to, amount);
        assembly { return(0, 0) }
    }
}

/// Like USDT: neither of them returns any data.
contract UsdtStyleToken is BnbStyleToken {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        assembly { return(0, 0) }
    }
}

/// Keeps 2% of every transfer, so the receiver gets less than was sent.
contract FeeOnTransferToken is Token {
    function _move(address from, address to, uint256 amount) internal override {
        balanceOf[from] -= amount;
        balanceOf[to] += amount - amount / 50;
    }
}

/// Like USDC: the issuer can block an address from sending or receiving.
contract BlocklistToken is Token {
    mapping(address => bool) public blocked;

    function setBlocked(address account, bool value) external {
        blocked[account] = value;
    }

    function _move(address from, address to, uint256 amount) internal override {
        require(!blocked[from] && !blocked[to], "blocked");
        super._move(from, to, amount);
    }
}

/// A loan token written by an attacker. The marketplace calls transferFrom on it, and each time
/// it can call straight back into the marketplace before that function has finished.
contract HostileLoanToken {
    LoanMarketPlace internal immutable market;
    Token internal immutable collateral;
    bytes internal callback;
    uint256 internal callbacksLeft;
    uint256 public mostCollateralHeld;

    constructor(LoanMarketPlace _market, Token _collateral) {
        market = _market;
        collateral = _collateral;
        market.makeNewAccount();
        collateral.approve(address(market), type(uint256).max);
    }

    function arm(bytes memory data, uint256 times) external {
        callback = data;
        callbacksLeft = times;
    }

    function transferFrom(address, address, uint256) external returns (bool) {
        if (callbacksLeft > 0) {
            callbacksLeft--;
            (bool ok,) = address(market).call(callback);
            ok; // a failed callback is ignored, so the attacker still gets whatever else works
        }
        uint256 held = collateral.balanceOf(address(this));
        if (held > mostCollateralHeld) mostCollateralHeld = held;
        return true;
    }
}
