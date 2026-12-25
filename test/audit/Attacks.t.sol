// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoanMarketPlace} from "target/LoanMarketPlace.sol";
import {
    Token,
    ReturnsFalseToken,
    BnbStyleToken,
    UsdtStyleToken,
    FeeOnTransferToken,
    BlocklistToken,
    HostileLoanToken
} from "./Tokens.sol";

/// Each test tries one attack or failure from the report and checks that it no longer works.
///   forge test --match-contract Attacks                             the fixed contract: all pass
///   FOUNDRY_PROFILE=original forge test --match-contract Attacks    as first published: all fail except M-02,
///                                                                   and most messages show the loss
contract Attacks is Test {
    LoanMarketPlace internal market;
    Token internal weth = new Token();
    Token internal usdc = new Token();

    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice"); // honest borrower with 100 WETH locked in the contract
    address internal bob = makeAddr("bob"); // honest lender
    address internal mallory = makeAddr("mallory"); // attacker

    function setUp() public {
        vm.startPrank(owner);
        market = new LoanMarketPlace();
        market.approvedOrDenyCollateralToken(address(weth), true);
        vm.stopPrank();

        vm.prank(alice);
        market.makeNewAccount();
        vm.prank(bob);
        market.makeNewAccount();
        vm.prank(mallory);
        market.makeNewAccount();

        // The money every attack below is after: Alice's 100 WETH, backing her loan from Bob.
        _give(weth, alice, 100 ether);
        _give(usdc, bob, 200_000e6);
        _startLoan(alice, bob, address(usdc), 200_000e6, 100 ether);
    }

    // C-01: claimCollateral never checks whether the loan is still open

    function test_C01_collateralCanOnlyBeClaimedOnce() public {
        _give(weth, mallory, 10 ether);
        _give(usdc, mallory, 1);
        uint256 id = _startLoan(mallory, mallory, address(usdc), 1, 10 ether); // Mallory is both borrower and lender
        vm.warp(block.timestamp + 30 days + 1);

        vm.startPrank(mallory);
        for (uint256 i = 0; i < 11; i++) {
            try market.claimCollateral(id) {} catch {}
        }
        assertEq(weth.balanceOf(mallory), 9.9 ether, "attacker put in 10 WETH and holds");
    }

    function test_C01_repaidLenderCannotAlsoTakeCollateral() public {
        _give(weth, alice, 10 ether);
        _give(usdc, mallory, 20_000e6);
        uint256 id = _startLoan(alice, mallory, address(usdc), 20_000e6, 10 ether);
        _give(usdc, alice, 20_000e6);
        vm.prank(alice);
        market.repayLoan(id);
        vm.warp(block.timestamp + 30 days + 1);

        vm.prank(mallory);
        try market.claimCollateral(id) {} catch {}
        assertEq(weth.balanceOf(mallory), 0, "lender was repaid in full and also took");
    }

    // C-02: repayLoan pays out before it marks the loan as repaid

    function test_C02_loanTokenCannotReenterRepayLoan() public {
        (HostileLoanToken attacker, uint256 id) = _startHostileLoan(10 ether);

        attacker.arm(abi.encodeCall(market.repayLoan, (id)), 10);
        vm.prank(address(attacker));
        market.repayLoan(id);
        assertEq(weth.balanceOf(address(attacker)), 9.9 ether, "attacker put in 10 WETH and holds");
    }

    function test_C02_loanTokenCannotUseCollateralBeforeItArrives() public {
        HostileLoanToken attacker = new HostileLoanToken(market, weth);
        weth.mint(address(attacker), 1 ether); // just the platform fee
        uint256 id = _bidOnLoan(address(attacker), address(attacker), address(attacker), 1, 100 ether);

        attacker.arm(abi.encodeCall(market.repayLoan, (id)), 1);
        vm.prank(address(attacker));
        try market.selectBid(id, 0) {} catch {}
        assertLe(attacker.mostCollateralHeld(), 1 ether, "attacker owned 1 WETH and at one point controlled");
    }

    // H-01: transfer results are ignored

    function test_H01_borrowerCannotRepayWithNothing() public {
        ReturnsFalseToken zrx = new ReturnsFalseToken();
        _give(zrx, bob, 1000 ether);
        _give(weth, mallory, 10 ether);
        uint256 id = _startLoan(mallory, bob, address(zrx), 1000 ether, 10 ether);

        vm.prank(mallory); // still holds the 1000 ZRX and never approved the marketplace to take it back
        try market.repayLoan(id) {} catch {}
        assertEq(weth.balanceOf(mallory), 0, "borrower kept the loan and also got back");
    }

    function test_H01_lenderCannotTakeCollateralWithoutLending() public {
        ReturnsFalseToken zrx = new ReturnsFalseToken(); // Mallory has none
        _give(weth, alice, 10 ether);
        uint256 id = _bidOnLoan(alice, mallory, address(zrx), 1000 ether, 10 ether);

        vm.prank(alice);
        try market.selectBid(id, 0) {} catch {}
        assertEq(weth.balanceOf(alice), 10 ether, "borrower received no loan and is left with");
    }

    function test_H01_bnbStyleCollateralIsNotTrapped() public {
        _switchCollateralTo(new BnbStyleToken());
        _give(usdc, bob, 1);
        uint256 id = _startLoan(alice, bob, address(usdc), 1, 10 ether);

        _give(usdc, alice, 1);
        vm.prank(alice);
        try market.repayLoan(id) {} catch {}
        assertEq(weth.balanceOf(alice), 9.9 ether, "borrower cannot get the collateral out and holds");
    }

    function test_H01_bnbStyleCollateralReachesLenderAndOwner() public {
        _switchCollateralTo(new BnbStyleToken());
        _give(usdc, bob, 1);
        uint256 id = _startLoan(alice, bob, address(usdc), 1, 10 ether);
        vm.warp(block.timestamp + 30 days + 1); // Alice missed the deadline

        vm.prank(bob);
        try market.claimCollateral(id) {} catch {}
        vm.prank(owner);
        try market.claimERC20(address(weth), 0.1 ether) {} catch {}
        assertEq(weth.balanceOf(bob), 9.9 ether, "lender cannot get the collateral out and holds");
        assertEq(weth.balanceOf(owner), 0.1 ether, "owner cannot get the fee out and holds");
    }

    function test_H01_usdtStyleTokensCanBeCollateral() public {
        _switchCollateralTo(new UsdtStyleToken());
        _give(usdc, bob, 1);
        uint256 id = _bidOnLoan(alice, bob, address(usdc), 1, 10 ether);

        vm.prank(alice);
        try market.selectBid(id, 0) {} catch {}
        assertEq(weth.balanceOf(address(market)), 10 ether, "loan cannot start, contract received");
    }

    function test_H01_usdtStyleTokensCanBeLent() public {
        UsdtStyleToken usdt = new UsdtStyleToken();
        _give(usdt, bob, 1000e6);
        _give(weth, alice, 1 ether);
        uint256 id = _bidOnLoan(alice, bob, address(usdt), 1000e6, 1 ether);

        vm.prank(alice);
        try market.selectBid(id, 0) {} catch {}
        assertEq(usdt.balanceOf(alice), 1000e6, "loan cannot start, borrower received");
    }

    // M-01: the owner can withdraw everything, not just fees

    function test_M01_ownerCannotTakeUserCollateral() public {
        vm.prank(owner);
        try market.claimERC20(address(weth), 100 ether) {} catch {}
        assertEq(weth.balanceOf(owner), 0, "owner took user collateral");
    }

    function test_M01_ownerCannotTakeCollateralInTheMiddleOfARepayment() public {
        // The owner is itself the hostile loan token, so it gets control halfway through repayLoan.
        (HostileLoanToken attacker, uint256 id) = _startHostileLoan(10 ether);
        vm.prank(owner);
        market.transferOwnership(address(attacker));

        attacker.arm(abi.encodeCall(market.claimERC20, (address(weth), 10 ether)), 1);
        vm.prank(address(attacker));
        market.repayLoan(id);
        assertGe(weth.balanceOf(address(market)), 100 ether, "Alice's 100 WETH shrank to");
    }

    // M-02: if either side cannot receive its tokens, the loan cannot be repaid. Still open, see the report.
    // These two tests show a problem that is still there, so they pass on both versions.

    function test_M02_OPEN_lenderCanBlockRepayment() public {
        BlocklistToken loanToken = new BlocklistToken();
        _give(loanToken, mallory, 10_000e6);
        _give(weth, alice, 10 ether);
        uint256 id = _startLoan(alice, mallory, address(loanToken), 10_000e6, 10 ether);

        loanToken.setBlocked(mallory, true); // Mallory can no longer receive this token
        _give(loanToken, alice, 0); // approves the marketplace, she still holds the 10,000 she borrowed
        vm.prank(alice);
        vm.expectRevert("blocked"); // Alice has the money and is on time, but cannot repay
        market.repayLoan(id);

        vm.warp(block.timestamp + 30 days + 1);
        vm.prank(mallory);
        market.claimCollateral(id);
        assertEq(weth.balanceOf(mallory), 9.9 ether);
    }

    function test_M02_OPEN_blockedBorrowerCannotRepay() public {
        BlocklistToken collateral = new BlocklistToken();
        _switchCollateralTo(collateral);
        _give(usdc, bob, 10_000e6);
        uint256 id = _startLoan(alice, bob, address(usdc), 10_000e6, 10 ether);

        collateral.setBlocked(alice, true); // Alice can no longer receive her collateral
        _give(usdc, alice, 0); // approves the marketplace, she still holds the 10,000 she borrowed
        vm.prank(alice);
        vm.expectRevert("blocked"); // she has the money and is on time, but cannot repay
        market.repayLoan(id);

        vm.warp(block.timestamp + 30 days + 1);
        vm.prank(bob);
        market.claimCollateral(id);
        assertEq(collateral.balanceOf(bob), 9.9 ether);
    }

    // M-03: a bid cannot be withdrawn

    function test_M03_lenderCanWithdrawABid() public {
        _give(weth, mallory, 10 ether);
        _give(usdc, bob, 10_000e6);
        uint256 id = _bidOnLoan(mallory, bob, address(usdc), 10_000e6, 10 ether);

        bytes memory cancel = abi.encodeWithSignature("cancelBid(uint256,uint256)", id, 0); // not in the original
        vm.prank(alice);
        (bool ok,) = address(market).call(cancel);
        assertFalse(ok, "a stranger canceled Bob's bid");
        vm.prank(bob); // WETH has crashed since Bob made the bid
        (ok,) = address(market).call(cancel);
        vm.prank(mallory);
        try market.selectBid(id, 0) {} catch {}
        assertEq(usdc.balanceOf(bob), 10_000e6, "lender wanted out but was made to lend, and is left with");
    }

    // M-04: collateral that charges a fee on every transfer leaves the contract short

    function test_M04_feeOnTransferCollateralIsRejected() public {
        _switchCollateralTo(new FeeOnTransferToken());
        _give(usdc, bob, 1);
        uint256 id = _bidOnLoan(alice, bob, address(usdc), 1, 10 ether);

        vm.prank(alice);
        vm.expectRevert("Collateral not received in full");
        market.selectBid(id, 0);
    }

    // Low severity

    function test_L01_delistedCollateralCannotStartALoan() public {
        _give(weth, alice, 10 ether);
        _give(usdc, bob, 1);
        uint256 id = _bidOnLoan(alice, bob, address(usdc), 1, 10 ether);
        vm.prank(owner);
        market.approvedOrDenyCollateralToken(address(weth), false);

        vm.prank(alice);
        vm.expectRevert("Collateral Token Not Approved");
        market.selectBid(id, 0);
    }

    function test_L02_lenderCannotClaimWhileRepaymentIsStillAllowed() public {
        _give(weth, alice, 10 ether);
        _give(usdc, bob, 1);
        uint256 id = _startLoan(alice, bob, address(usdc), 1, 10 ether);
        vm.warp(block.timestamp + 30 days); // the last second in which Alice may repay

        vm.prank(bob);
        vm.expectRevert("Cannot claim collateral until loan duration is over");
        market.claimCollateral(id);
    }

    function test_L03_etherIsNotAccepted() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool accepted,) = address(market).call{value: 1 ether}("");
        assertFalse(accepted, "ether was accepted and can never be withdrawn");
    }

    function test_L04_durationCannotFreezeALoan() public {
        // With a duration this long, startTime + duration overflows, and neither side can ever close the loan.
        vm.prank(mallory);
        vm.expectRevert("Loan Duration too Long");
        market.submitLoanRequest(1, address(usdc), type(uint256).max, address(weth), 10 ether);
    }

    // Helpers

    /// Mints tokens and lets the marketplace move them.
    function _give(Token token, address to, uint256 amount) internal {
        token.mint(to, amount);
        vm.prank(to);
        token.approve(address(market), type(uint256).max);
    }

    /// From here on `weth` is this token. Alice gets 10 of it.
    function _switchCollateralTo(Token token) internal {
        weth = token;
        vm.prank(owner);
        market.approvedOrDenyCollateralToken(address(token), true);
        _give(token, alice, 10 ether);
    }

    function _bidOnLoan(address borrower, address lender, address loanToken, uint256 amount, uint256 collateral)
        internal
        returns (uint256 id)
    {
        vm.prank(borrower);
        id = market.submitLoanRequest(amount, loanToken, 30 days, address(weth), collateral);
        vm.prank(lender);
        market.createBid(id, 0);
        vm.warp(block.timestamp + 7 days);
    }

    function _startLoan(address borrower, address lender, address loanToken, uint256 amount, uint256 collateral)
        internal
        returns (uint256 id)
    {
        id = _bidOnLoan(borrower, lender, loanToken, amount, collateral);
        vm.prank(borrower);
        market.selectBid(id, 0);
    }

    /// The attacker is the borrower, the lender and the loan token at once, so the loan itself costs nothing.
    function _startHostileLoan(uint256 collateral) internal returns (HostileLoanToken attacker, uint256 id) {
        attacker = new HostileLoanToken(market, weth);
        weth.mint(address(attacker), collateral);
        id = _startLoan(address(attacker), address(attacker), address(attacker), 1, collateral);
    }
}
