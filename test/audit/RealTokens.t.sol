// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoanMarketPlace} from "target/LoanMarketPlace.sol";

interface IToken {
    function balanceOf(address account) external view returns (uint256);
}

/// The borrower's side of H-01 with the real token contracts from Ethereum. Needs a mainnet node:
///   forge test --match-contract RealTokens --fork-url https://ethereum-rpc.publicnode.com
/// Skipped without --fork-url. With FOUNDRY_PROFILE=original in front, all four fail.
contract RealTokens is Test {
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant BNB = 0xB8c77482e45F1F44dE1745F52C74426C631bDD52;
    address internal constant ZRX = 0xE41d2489571d322189246DaFA5ebDe1F4699F498;
    address internal constant BAT = 0x0D8775F648430679A709E98d2b0Cb6250d2887EF;

    LoanMarketPlace internal market;
    address internal borrower = makeAddr("borrower");
    address internal lender = makeAddr("lender");

    function setUp() public {
        vm.skip(block.chainid != 1);
        market = new LoanMarketPlace();
        market.approvedOrDenyCollateralToken(WETH, true);
        market.approvedOrDenyCollateralToken(BNB, true);
        vm.prank(borrower);
        market.makeNewAccount();
        vm.prank(lender);
        market.makeNewAccount();
    }

    function test_H01_zrxLoanCannotBeRepaidWithNothing() public {
        _tryToRepayWithNothing(ZRX);
    }

    function test_H01_batLoanCannotBeRepaidWithNothing() public {
        _tryToRepayWithNothing(BAT);
    }

    function test_H01_bnbCollateralIsNotTrapped() public {
        uint256 id = _bidOnLoan(WETH, 1 ether, BNB, 10 ether);
        vm.startPrank(borrower);
        market.selectBid(id, 0);
        _approve(WETH);
        try market.repayLoan(id) {} catch {}
        assertEq(IToken(BNB).balanceOf(borrower), 9.9 ether, "borrower cannot get the collateral out and holds");
    }

    function test_H01_usdtCanBeLent() public {
        uint256 id = _bidOnLoan(USDT, 1000e6, WETH, 1 ether);
        vm.prank(borrower);
        try market.selectBid(id, 0) {} catch {}
        assertEq(IToken(USDT).balanceOf(borrower), 1000e6, "loan cannot start, borrower received");
    }

    function _tryToRepayWithNothing(address loanToken) internal {
        uint256 id = _bidOnLoan(loanToken, 1000 ether, WETH, 10 ether);
        vm.startPrank(borrower);
        market.selectBid(id, 0);
        try market.repayLoan(id) {} catch {} // still holds the loan and never approved the marketplace to take it back
        assertEq(IToken(WETH).balanceOf(borrower), 0, "borrower kept the loan and also got back");
    }

    function _bidOnLoan(address loanToken, uint256 amount, address collateralToken, uint256 collateral)
        internal
        returns (uint256 id)
    {
        deal(loanToken, lender, amount);
        deal(collateralToken, borrower, collateral);
        vm.startPrank(borrower);
        _approve(collateralToken);
        id = market.submitLoanRequest(amount, loanToken, 30 days, collateralToken, collateral);
        vm.stopPrank();
        vm.startPrank(lender);
        _approve(loanToken);
        market.createBid(id, 0);
        vm.stopPrank();
        vm.warp(block.timestamp + 7 days);
    }

    /// A raw call, because USDT's approve returns nothing.
    function _approve(address token) internal {
        (bool ok,) = token.call(abi.encodeWithSignature("approve(address,uint256)", market, type(uint256).max));
        require(ok, "approve failed");
    }
}
