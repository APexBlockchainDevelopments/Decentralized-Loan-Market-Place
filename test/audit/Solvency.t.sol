// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoanMarketPlace} from "target/LoanMarketPlace.sol";
import {Library} from "target/libraries/Library.sol";
import {Token, HostileLoanToken} from "./Tokens.sol";

/// The fuzzer calls these functions in random order with random values. They cover what users,
/// the owner and a hostile loan token can do with a loan.
contract Handler is Test {
    LoanMarketPlace internal market;
    Token internal weth;
    Token internal usdc = new Token();
    HostileLoanToken internal hostile;
    address internal owner;

    address[4] internal users = [address(0xA1), address(0xA2), address(0xA3), address(0xA4)];
    uint256[] internal loanIds;

    uint256 public feesEarned;
    uint256 public withdrawnByOwner;

    constructor(LoanMarketPlace _market, Token _weth, address _owner) {
        (market, weth, owner) = (_market, _weth, _owner);
        hostile = new HostileLoanToken(market, weth);
        for (uint256 i = 0; i < users.length; i++) {
            vm.startPrank(users[i]);
            market.makeNewAccount();
            weth.approve(address(market), type(uint256).max);
            usdc.approve(address(market), type(uint256).max);
            vm.stopPrank();
        }
    }

    function startLoan(uint256 borrowerSeed, uint256 lenderSeed, uint256 collateral, uint256 duration) external {
        address borrower = users[borrowerSeed % users.length];
        address lender = users[lenderSeed % users.length]; // sometimes the same person
        usdc.mint(lender, 1000e6);
        _startLoan(borrower, lender, address(usdc), collateral, duration);
    }

    function startHostileLoan(uint256 collateral, uint256 duration, uint256 callbackSeed) external {
        _armHostileToken(loanIds.length, callbackSeed);
        _startLoan(address(hostile), address(hostile), address(hostile), collateral, duration);
    }

    function repay(uint256 loanSeed, uint256 callbackSeed) external {
        if (loanIds.length == 0) return;
        uint256 id = loanIds[loanSeed % loanIds.length];
        Library.Loan memory loan = market.getLoan(id);
        usdc.mint(loan.borrower, 2000e6);
        _armHostileToken(id, callbackSeed);
        vm.prank(loan.borrower);
        try market.repayLoan(id) {
            feesEarned += market.calculatePlatformFees(loan.collateralAmount);
        } catch {}
    }

    function claim(uint256 loanSeed) external {
        if (loanIds.length == 0) return;
        uint256 id = loanIds[loanSeed % loanIds.length];
        Library.Loan memory loan = market.getLoan(id);
        vm.prank(loan.bid.lender);
        try market.claimCollateral(id) {
            feesEarned += market.calculatePlatformFees(loan.collateralAmount);
        } catch {}
    }

    function ownerWithdraw(uint256 amount) external {
        amount = bound(amount, 0, weth.balanceOf(address(market)));
        vm.prank(owner);
        try market.claimERC20(address(weth), amount) {
            withdrawnByOwner += amount;
        } catch {}
    }

    function passTime(uint256 time) external {
        vm.warp(block.timestamp + bound(time, 1 hours, 30 days));
    }

    function activeCollateral() public view returns (uint256 total) {
        for (uint256 i = 0; i < loanIds.length; i++) {
            Library.Loan memory loan = market.getLoan(loanIds[i]);
            if (loan.loanStatus == Library.LoanStatus.InProgress) total += loan.collateralAmount;
        }
    }

    function _startLoan(address borrower, address lender, address loanToken, uint256 collateral, uint256 duration)
        internal
    {
        collateral = bound(collateral, 1 ether, 100 ether);
        weth.mint(borrower, collateral);
        vm.prank(borrower);
        uint256 id = market.submitLoanRequest(
            1000e6, loanToken, bound(duration, 1 hours + 1, 90 days), address(weth), collateral
        );
        loanIds.push(id);
        vm.prank(lender);
        market.createBid(id, 500);
        vm.warp(block.timestamp + 7 days);
        vm.prank(borrower);
        market.selectBid(id, 0);
    }

    /// When the marketplace next calls the hostile token, it calls back with one of these, up to 3 times.
    function _armHostileToken(uint256 id, uint256 seed) internal {
        bytes[3] memory callbacks = [
            abi.encodeCall(market.repayLoan, (id)),
            abi.encodeCall(market.claimCollateral, (id)),
            abi.encodeCall(market.selectBid, (id, 0))
        ];
        hostile.arm(callbacks[seed % 3], (seed >> 8) % 4);
    }
}

contract Solvency is Test {
    LoanMarketPlace internal market;
    Token internal weth;
    Handler internal handler;

    function setUp() public {
        market = new LoanMarketPlace();
        weth = new Token();
        market.approvedOrDenyCollateralToken(address(weth), true);
        handler = new Handler(market, weth, address(this));
        targetContract(address(handler));
    }

    /// The contract always holds at least the collateral of every loan in progress.
    function invariant_activeLoansAreFullyBacked() public view {
        assertGe(weth.balanceOf(address(market)), handler.activeCollateral());
    }

    /// Nothing is lost or created: everything in the contract is either active collateral or an earned fee.
    function invariant_everyTokenIsAccountedFor() public view {
        assertEq(
            weth.balanceOf(address(market)) + handler.withdrawnByOwner(),
            handler.activeCollateral() + handler.feesEarned()
        );
    }

    /// Runs after every sequence: the owner can still withdraw every fee earned so far.
    function afterInvariant() public {
        market.claimERC20(address(weth), handler.feesEarned() - handler.withdrawnByOwner());
    }
}
