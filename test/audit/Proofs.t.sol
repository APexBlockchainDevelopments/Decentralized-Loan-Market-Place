// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoanMarketPlace} from "target/LoanMarketPlace.sol";
import {Library} from "target/libraries/Library.sol";
import {Token} from "./Tokens.sol";

/// The Halmos cheat codes used below.
interface SVM {
    function enableSymbolicStorage(address account) external;
    function createCalldata(string memory contractName) external pure returns (bytes memory);
}

/// Added by the fix, so the original contract does not have it.
interface TracksLockedCollateral {
    function getLockedCollateral(address token) external view returns (uint256);
}

SVM constant svm = SVM(address(uint160(uint256(keccak256("svm cheat code")))));

/// A hostile loan token. When the marketplace calls it, it calls back once with any function and any arguments.
contract CallsBackWithAnything {
    LoanMarketPlace internal immutable market;
    bool internal calledBack;

    constructor(LoanMarketPlace _market) {
        market = _market;
    }

    function transferFrom(address, address, uint256) external returns (bool) {
        if (!calledBack) {
            calledBack = true;
            (bool ok,) = address(market).call(svm.createCalldata("LoanMarketPlace"));
            ok; // a failed callback is ignored
        }
        return true;
    }
}

/// Run with Halmos, not forge. A fuzzer tries random values. Halmos covers every value of every
/// argument at once, and either proves the assertion or returns the values that break it.
contract Proofs is Test {
    LoanMarketPlace internal market;
    Token internal weth;
    Token internal usdc;
    address internal borrower = address(0xB0);
    address internal lender = address(0x1E);

    /// Only deploys. Halmos keeps every value written here fixed, and proofs 2 to 6 need them unknown.
    function setUp() public {
        market = new LoanMarketPlace();
        weth = new Token();
        usdc = new Token();
        new CallsBackWithAnything(market); // proofs 2 to 6 let any loan use it as its loan token
    }

    // Proof 1: once a loan has paid out its collateral, a second repayment or claim pays nothing.
    // For any amounts, duration, timing and caller, whether the first payout was a repayment or a claim.

    function check_collateralIsPaidOutOnce(
        uint256 collateral,
        uint256 othersCollateral,
        uint256 duration,
        uint256 firstTime,
        uint256 secondTime,
        bool repayFirst,
        bool repaySecond,
        address secondCaller
    ) public {
        market.approvedOrDenyCollateralToken(address(weth), true);
        _startLoan(address(0xA1), address(0xA2), othersCollateral, 30 days); // there must be something to steal
        uint256 id = _startLoan(borrower, lender, collateral, duration);

        vm.assume(firstTime >= block.timestamp);
        vm.warp(firstTime);
        vm.prank(repayFirst ? borrower : lender);
        repayFirst ? market.repayLoan(id) : market.claimCollateral(id);
        uint256 left = weth.balanceOf(address(market));

        vm.assume(secondTime >= firstTime);
        vm.warp(secondTime);
        bytes memory secondCall =
            repaySecond ? abi.encodeCall(market.repayLoan, (id)) : abi.encodeCall(market.claimCollateral, (id));
        vm.prank(secondCaller);
        (bool ok,) = address(market).call(secondCall);
        ok; // whether or not the call went through, no collateral may have left
        assert(weth.balanceOf(address(market)) == left);
    }

    // Proofs 2 to 6 are one argument by induction, and together they say that the contract always holds
    // the collateral of every active loan. Take ANY state in which that is true, not just the states a
    // test can reach. Let anyone call any function, with any arguments, at any time, while a hostile
    // loan token calls back into the contract. Afterwards it is still true. It is also true at deployment,
    // so it is true after every possible sequence of calls.

    /// The starting point: right after deployment there are no loans and no bids, and nothing is locked.
    function check_trueAtDeployment(uint256 id, uint256 bidId) public view {
        assert(_isWellFormed(id, market.getLoan(id)));
        assert(_activeCollateral(market.getLoan(id)) == 0);
        assert(_lockedCollateral() == 0);
        assert(market.getBid(id, bidId).lender != address(market));
    }

    /// Proof 2: the contract holds at least as much as its own record says is locked.
    function check_contractHoldsAllLockedCollateral(address owner, address caller, uint256 time) public {
        _startFromAnyState(owner, caller);
        vm.assume(weth.balanceOf(address(market)) >= _lockedCollateral());

        bytes memory data = svm.createCalldata("LoanMarketPlace");
        vm.assume(market.getBid(_firstArgument(data), _secondArgument(data)).lender != address(market)); // proof 6
        _call(caller, time, data);

        assert(weth.balanceOf(address(market)) >= _lockedCollateral());
    }

    /// Proof 3: that record is always the sum of all active loans. `others` stands for every loan except `id`.
    function check_lockedCollateralIsTheSumOfActiveLoans(address owner, address caller, uint256 time, uint256 id)
        public
    {
        _startFromAnyState(owner, caller);
        uint256 active = _checkLoan(id);
        vm.assume(_lockedCollateral() >= active);
        uint256 others = _lockedCollateral() - active;

        bytes memory data = svm.createCalldata("LoanMarketPlace");
        if (_worksOnALoan(data)) vm.assume(_firstArgument(data) == id);
        _call(caller, time, data);

        assert(_lockedCollateral() == others + _activeCollateral(market.getLoan(id)));
    }

    /// Proof 4: a call never changes the collateral of a loan it was not made for.
    function check_otherLoansAreUntouched(address owner, address caller, uint256 time, uint256 otherId) public {
        _startFromAnyState(owner, caller);
        uint256 activeBefore = _checkLoan(otherId);

        bytes memory data = svm.createCalldata("LoanMarketPlace");
        if (_worksOnALoan(data)) vm.assume(_firstArgument(data) != otherId);
        _call(caller, time, data);

        assert(_activeCollateral(market.getLoan(otherId)) == activeBefore);
    }

    /// Proof 5: the rules in _isWellFormed, which the other proofs start from, keep holding for every loan.
    function check_everyLoanStaysWellFormed(address owner, address caller, uint256 time, uint256 id) public {
        _startFromAnyState(owner, caller);
        vm.assume(_isWellFormed(id, market.getLoan(id)));

        _call(caller, time, svm.createCalldata("LoanMarketPlace"));

        assert(_isWellFormed(id, market.getLoan(id)));
    }

    /// Proof 6: the marketplace itself is never the lender of a bid. WETH lets everyone move their own tokens
    /// without an approval, so a loan lent by the marketplace would be paid out of the borrowers' collateral.
    function check_marketplaceIsNeverALender(address owner, address caller, uint256 time, uint256 id, uint256 bidId)
        public
    {
        _startFromAnyState(owner, caller);
        vm.assume(market.getBid(id, bidId).lender != address(market));

        _call(caller, time, svm.createCalldata("LoanMarketPlace"));

        assert(market.getBid(id, bidId).lender != address(market));
    }

    function _startFromAnyState(address owner, address caller) internal {
        svm.enableSymbolicStorage(address(market)); // every loan, bid, balance and setting is now unknown
        svm.enableSymbolicStorage(address(weth));
        market.transferOwnership(owner); // and the owner can be anyone, including the hostile loan token
        vm.assume(caller != address(0) && caller != address(market)); // nobody can call from these
        _checkLoan(market.totalNumberOfLoans()); // the next loan to be created
    }

    function _checkLoan(uint256 id) internal view returns (uint256 activeCollateral) {
        Library.Loan memory loan = market.getLoan(id);
        vm.assume(_isWellFormed(id, loan));
        return _activeCollateral(loan);
    }

    /// True for every loan in every real state (proof 5):
    /// id not handed out yet => no borrower => no lender => not started.
    function _isWellFormed(uint256 id, Library.Loan memory loan) internal view returns (bool) {
        bool notHandedOut = id >= market.totalNumberOfLoans();
        bool noBorrower = loan.borrower == address(0);
        bool noLender = loan.bid.lender == address(0);
        bool notStarted = loan.loanStatus == Library.LoanStatus.Proposed;
        bool borrowerRules = _and(_implies(notHandedOut, noBorrower), _implies(noBorrower, noLender));
        return _and(borrowerRules, _implies(noLender, notStarted));
    }

    /// The loan's collateral if the loan is in progress and backed by WETH, otherwise 0.
    function _activeCollateral(Library.Loan memory loan) internal view returns (uint256 amount) {
        bool active = _and(loan.loanStatus == Library.LoanStatus.InProgress, loan.collateralToken == address(weth));
        amount = loan.collateralAmount;
        assembly { amount := and(amount, sub(0, active)) } // sub(0, 1) is all ones, sub(0, 0) is zero
    }

    // Logic without jumps. Every `if`, `&&` or `||` doubles the number of paths Halmos has to follow.

    function _and(bool a, bool b) internal pure returns (bool c) {
        assembly { c := and(a, b) }
    }

    function _implies(bool a, bool b) internal pure returns (bool c) {
        assembly { c := or(iszero(a), b) }
    }

    function _lockedCollateral() internal view returns (uint256) {
        return TracksLockedCollateral(address(market)).getLockedCollateral(address(weth));
    }

    function _call(address caller, uint256 time, bytes memory data) internal {
        vm.warp(time);
        vm.prank(caller);
        (bool ok,) = address(market).call(data);
        vm.assume(ok); // a failed call changes nothing, so only successful ones are worth checking
    }

    function _worksOnALoan(bytes memory data) internal view returns (bool) {
        bytes4 selector = bytes4(data);
        return selector == market.createBid.selector || selector == market.selectBid.selector
            || selector == market.repayLoan.selector || selector == market.claimCollateral.selector;
    }

    function _firstArgument(bytes memory data) internal pure returns (uint256 value) {
        assembly { value := mload(add(data, 36)) }
    }

    function _secondArgument(bytes memory data) internal pure returns (uint256 value) {
        assembly { value := mload(add(data, 68)) }
    }

    function _startLoan(address _borrower, address _lender, uint256 collateral, uint256 duration)
        internal
        returns (uint256 id)
    {
        weth.mint(_borrower, collateral);
        usdc.mint(_borrower, 2000e6); // more than enough to repay
        usdc.mint(_lender, 1000e6);
        vm.startPrank(_borrower);
        market.makeNewAccount();
        weth.approve(address(market), collateral);
        usdc.approve(address(market), type(uint256).max);
        id = market.submitLoanRequest(1000e6, address(usdc), duration, address(weth), collateral);
        vm.stopPrank();
        vm.startPrank(_lender);
        market.makeNewAccount();
        usdc.approve(address(market), 1000e6);
        market.createBid(id, 0); // interest only affects the loan token, not the collateral
        vm.stopPrank();
        vm.warp(block.timestamp + 7 days);
        vm.prank(_borrower);
        market.selectBid(id, 0);
    }
}
