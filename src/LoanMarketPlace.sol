// SPDX-License-Identifier: MIT
pragma solidity 0.8.23;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Library} from "./libraries/Library.sol";

contract LoanMarketPlace is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 private accountIds; //Used to keep track of Accounts
    uint256 private loanIds;  //Used to keep track of loans
    uint256 constant private platFormFee = 100;
    uint256 constant private maxDuration = 3650 days; //Without a limit, startTime + duration can overflow and freeze the loan

    mapping(address => bool) private approvedCollateralTokens; //Used for tokens that are approved for collateral usage. 

    mapping(address => Library.Account) private accounts; // Mapping to track existence of proposedLoans
    mapping(address => bool) private accountExists;     // Mapping to track existence of accounts | "Does 0x0123 have an account?"
    mapping(uint256 => Library.Loan) private loans; // Mapping to track existence of proposedLoans    
    mapping(uint256 loanId => mapping(uint256 bidId=> Library.Bid)) private loanOffers; // Create a separate mapping for offers

    mapping(address => uint256[]) private borrowerToLoansTheyProposed;
    mapping(address => uint256[2][]) private lenderToAllLoansBidOn;

    mapping(address => uint256) private lockedCollateral; // Per token: collateral that belongs to loans still in progress


    constructor() Ownable(msg.sender){}

    /**
     * @param _token This is the name of the token to be used for collateral
     * @param _approval Approve or deny token
     * @dev This function allows the admin to add collateral tokens to an approved or denied list
     */
    function approvedOrDenyCollateralToken(address _token, bool _approval) public onlyOwner {
        approvedCollateralTokens[_token] = _approval;
    }


    /**
     * @dev This function allows users to make an account which is necessary making loan requests or bids on loans
     */
    function makeNewAccount() external {
        require(accounts[msg.sender].wallet == address(0), "Account already exists");
        
        accounts[msg.sender] = Library.Account({
            wallet : msg.sender,
            accountId : accountIds,
            creationTimeStamp : block.timestamp,
            totalAmountBorrowed : 0,
            requestedLoans : 0,
            successfulLoansCompletedAndRepaid : 0,
            totalAmountRepaid : 0,
            totalAmountLent : 0,
            loanBids : 0,
            totalLoans : 0
        });
        accountIds++;
    }


    /**
     * @param amount amount of token to borrow
     * @param tokenToBorrow The address of the token to borrow
     * @param duration The amount of time in seconds to borrow the token
     * @param tokenToBorrow The address of the token to borrow
     * @dev This function allows users to make an account which is necessary making loan requests or bidding on loans
     */
    function submitLoanRequest(
        uint256 amount, 
        address tokenToBorrow, 
        uint256 duration, 
        address collateralToken,
        uint256 collateralAmount
    ) 
        external 
        returns(uint256)
    {
        require(accounts[msg.sender].wallet != address(0), "Account does not exist");
        require(approvedCollateralTokens[collateralToken], "Collateral Token Not Approved");
        require(duration > 3600, "Loan Duration too Short");
        require(duration <= maxDuration, "Loan Duration too Long");
        require(amount != 0, "Loan Amount cannot be zero");

        loans[loanIds] = Library.Loan({
            loanStatus: Library.LoanStatus.Proposed,
            loanId: loanIds,
            borrower: msg.sender,
            loanToken: tokenToBorrow,
            amount: amount,
            creationTimeStamp: block.timestamp,
            duration: duration,
            startTime: 0,
            collateralToken: collateralToken,  
            collateralAmount: collateralAmount,
            bid: Library.defaultBid(),
            bids: 0
        });

        borrowerToLoansTheyProposed[msg.sender].push(loanIds);
        loanIds++;

        return loanIds - 1;
    }

    /**
     * @param _loanId - this is the id of the loan the lender wants to bid on
     * @param _APRoffer The APR offer in basis points as determinted by the lender
     * @dev This function allows lenders to bid on loans providing the lowest APR to the borrower
     */
    function createBid(uint256 _loanId, uint256 _APRoffer) external {
        Library.Loan storage loan = loans[_loanId];
        require(accounts[msg.sender].wallet != address(0), "Account does not exist");
        require(loan.creationTimeStamp != 0, "Loan does not exist");
        require(block.timestamp <= (loan.creationTimeStamp + 7 days), "Bidding period for this loan has ended");

        loanOffers[_loanId][loan.bids] = Library.Bid({
            bidId : loan.bids,
            loanId : _loanId,
            lender : msg.sender,
            APRoffer : _APRoffer,
            timeStamp : block.timestamp,
            accepted : false
        });

        lenderToAllLoansBidOn[msg.sender].push([_loanId, loan.bids]);
        loan.bids++;
    }

    /**
     * @param _loanId - this is the id of the loan the lender bid on
     * @param _bidId - this is the id of the bid the lender wants to cancel
     * @dev This function allows lenders to withdraw a bid that has not been selected yet.
     * It stays in the list of bids as an empty entry, with address 0 as its lender and an APR of 0.
     */
    function cancelBid(uint256 _loanId, uint256 _bidId) external {
        Library.Bid storage bid = loanOffers[_loanId][_bidId];
        require(bid.lender == msg.sender, "You are not the lender of this bid");
        require(!bid.accepted, "Bid has already been selected");
        delete loanOffers[_loanId][_bidId];
    }

    /**
     * @param _loanId - This is the id of the loan the borrower wishes to select as their lender
     * @param _selectedBid This is the particular bid the the borrower wants to select
     * @dev This function allows the borrower to select the bid they wish to use for the loan.
     */
    function selectBid(uint256 _loanId, uint256 _selectedBid) external nonReentrant {
        Library.Loan storage selectedLoan = loans[_loanId];
        require(selectedLoan.borrower == msg.sender, "You are not the borrower of this loan");
        require(selectedLoan.bid.lender == address(0), "Bid has already been selected");
        require(approvedCollateralTokens[selectedLoan.collateralToken], "Collateral Token Not Approved");
        require(block.timestamp >= selectedLoan.creationTimeStamp + 7 days, "Cannot select bid until bidding process is over");
        require(block.timestamp <= selectedLoan.creationTimeStamp + 14 days, "Bidding period has ended, this loan is dead");

        Library.Bid storage selectedBid = loanOffers[_loanId][_selectedBid];
        require(selectedBid.lender != address(0), "Bid does not exist");

        selectedBid.accepted = true;
        selectedLoan.bid = selectedBid;
        selectedLoan.loanStatus = Library.LoanStatus.InProgress;
        selectedLoan.startTime = block.timestamp;
        lockedCollateral[selectedLoan.collateralToken] += selectedLoan.collateralAmount;

        IERC20(selectedLoan.loanToken).safeTransferFrom(selectedLoan.bid.lender, selectedLoan.borrower, selectedLoan.amount);

        // Payouts are based on collateralAmount, so a token that delivers less (fee on transfer) must not get in
        IERC20 collateralToken = IERC20(selectedLoan.collateralToken);
        uint256 balanceBefore = collateralToken.balanceOf(address(this));
        collateralToken.safeTransferFrom(selectedLoan.borrower, address(this), selectedLoan.collateralAmount);
        require(collateralToken.balanceOf(address(this)) == balanceBefore + selectedLoan.collateralAmount, "Collateral not received in full");
    }

    /**
     * @param _loanId - This is the id of the loan the borrower wishes to repay
     * @dev This function allows borrower to repay the loan and claim the collateral back
     */
    function repayLoan(uint256 _loanId) external nonReentrant {
        Library.Loan storage selectedLoan = loans[_loanId];
        require(selectedLoan.borrower == msg.sender, "You are not the borrower of this loan");
        require(block.timestamp <= selectedLoan.startTime + selectedLoan.duration, "Loan repayment period has ended");
        require(selectedLoan.loanStatus == Library.LoanStatus.InProgress, "Loan is not in Progress");

        // Close the loan before any token moves, so a token that calls back in finds nothing left to take
        selectedLoan.loanStatus = Library.LoanStatus.Repaid;
        lockedCollateral[selectedLoan.collateralToken] -= selectedLoan.collateralAmount;

        uint256 totalAmountToBeRepaid = selectedLoan.amount + calculateInterest(selectedLoan.amount, selectedLoan.bid.APRoffer, selectedLoan.duration);
        IERC20(selectedLoan.loanToken).safeTransferFrom(selectedLoan.borrower, selectedLoan.bid.lender, totalAmountToBeRepaid);

        uint256 totalCollateralToBeRepaid = selectedLoan.collateralAmount - calculatePlatformFees(selectedLoan.collateralAmount);
        IERC20(selectedLoan.collateralToken).safeTransfer(selectedLoan.borrower, totalCollateralToBeRepaid);
    }

    /**
     * @param _loanId - This is the id of the loan the lender wants to claim the collateral
     * @dev This allowd the lender to claim collateral on a loan that has not be repaid
     */
    function claimCollateral(uint256 _loanId) external nonReentrant {
        Library.Loan storage selectedLoan = loans[_loanId];
        require(selectedLoan.bid.lender == msg.sender, "You are not the lender of this loan");
        require(selectedLoan.loanStatus == Library.LoanStatus.InProgress, "Loan is not in Progress");
        require(block.timestamp > selectedLoan.startTime + selectedLoan.duration, "Cannot claim collateral until loan duration is over");
    
        selectedLoan.loanStatus = Library.LoanStatus.Defaulted;
        lockedCollateral[selectedLoan.collateralToken] -= selectedLoan.collateralAmount;
    
        uint256 totalCollateralToBeRepaid = selectedLoan.collateralAmount - calculatePlatformFees(selectedLoan.collateralAmount);
        IERC20(selectedLoan.collateralToken).safeTransfer(msg.sender, totalCollateralToBeRepaid);
    }


    /**
     * @param _token - The Address of the ERC20 to be claimed - this would be a collateral token
     * @param _amount -  The amount the owner wishes to send
     * @dev This function allows for the owner to claim platform fees. Collateral that belongs to a loan in progress is off limits.
     */
    function claimERC20(address _token, uint256 _amount) external onlyOwner nonReentrant {
        uint256 available = IERC20(_token).balanceOf(address(this)) - lockedCollateral[_token];
        require(_amount <= available, "Amount includes locked collateral");
        IERC20(_token).safeTransfer(owner(), _amount);
    }


    /**
     * @param _amount - Amount of borrowed token
     * @param _apr - APR of the borrowed Loan
     * @param _duration - Amount f time in seconds the loan is requested for
     * @dev This function allows lenders to bid on loans providing the lowest APR to the borrower
     */
    function calculateInterest(uint256 _amount, uint256 _apr, uint256 _duration) public pure returns (uint) {
        // Interest = loan amount * APR * (loan duration / 365 days) / 10000 (to account for basis points)
        uint interest = (_amount * _apr * _duration) / (365 days * 10000);
        return interest;
    }

    /**
     * @param _collateralAmount - Amount of collateral, the platform fee is taken from that
     * @dev This function is to calculate the fees the platform will take from the collateral
     */
    function calculatePlatformFees(uint256 _collateralAmount) public pure returns (uint) {
        // platFormFee = collateral Amount *  platofrmFee / 10000 (to account for basis points)
        uint platformCosts = _collateralAmount * platFormFee / 10000; 
        return platformCosts;
    }

    ////Getter Functions/////
    function getAccount(address accountAddress) public view returns(Library.Account memory){
        return accounts[accountAddress];
    }

    function totalNumberOfLoans() public view returns(uint256){
        return loanIds;
    }

    function checkIfTokenIsApprovedForCollateral(address _token) public view returns(bool) {
        return approvedCollateralTokens[_token];
    }

    function getLockedCollateral(address _token) public view returns(uint256) {
        return lockedCollateral[_token];
    }

    function getLoan(uint256 loanId) public view returns(Library.Loan memory){
        return loans[loanId];
    }

    function getBid(uint256 loanId, uint256 bidId) public view returns(Library.Bid memory){
        return loanOffers[loanId][bidId];
    }

    function getAllLoansBasedOnBorrower(address _borrower) public view returns(uint256[] memory){
        return borrowerToLoansTheyProposed[_borrower];
    }

    function getAllBidsForProposedLoan(uint256 _loanId) public view returns(Library.Bid[] memory){
        Library.Loan memory proposedLoan = loans[_loanId];
        uint256 bidsCount = proposedLoan.bids;
    
        Library.Bid[] memory bids = new Library.Bid[](bidsCount);
    
        for(uint256 i = 0; i < bidsCount; i++){
            bids[i] = loanOffers[_loanId][i];
        }
        
        return bids;
    }

    function getBids(address lender) public view returns (uint256[2][] memory) {
        return lenderToAllLoansBidOn[lender];
    }

    function getSelectedBid(uint256 _loandId) public view returns(Library.Bid memory){
        return loans[_loandId].bid;
    }
}
