# Security review: LoanMarketPlace

**All 29 of the original tests passed while the contract could be drained.** Anyone with 10 WETH of collateral could take every other borrower's WETH. This review shows how, fixes it, and proves that the fixed contract always holds the collateral of every active loan, as long as that collateral is a standard ERC20 token.

| | |
|---|---|
| Reviewed | [`LoanMarketPlace.sol`][orig] and [`Library.sol`][lib] at commit `c86cb29`, 346 lines |
| Fixed version | [`src/LoanMarketPlace.sol`](../src/LoanMarketPlace.sol) |
| Result | 2 critical, 1 high, 4 medium, 4 low. 10 fixed, 1 open (M-02) |
| Date | December 2026 |

This is a review of the author's own contract, not an independent audit.

## How the contract works

A borrower asks for a loan and names the collateral. Lenders bid on the interest rate for 7 days, then the borrower has 7 more days to pick a bid. The contract holds the collateral until the borrower repays and gets it back, or misses the deadline and the lender takes it. Either way, 1% stays in the contract as a fee.

All collateral in the same token sits in one pool. That is why a mistake in one loan can cost every other borrower their money.

## Findings

| ID | Severity | Finding | Status |
|---|---|---|---|
| [C-01](#c-01-the-same-collateral-can-be-claimed-again-and-again) | Critical | The same collateral can be claimed again and again | Fixed |
| [C-02](#c-02-a-hostile-loan-token-makes-repayloan-pay-out-many-times) | Critical | A hostile loan token makes `repayLoan` pay out many times | Fixed |
| [H-01](#h-01-failed-token-transfers-count-as-successful) | High | Failed token transfers count as successful | Fixed |
| [M-01](#m-01-the-owner-can-withdraw-users-collateral) | Medium | The owner can withdraw users' collateral | Fixed |
| [M-02](#m-02-a-lender-can-block-repayment-and-take-the-collateral) | Medium | A lender can block repayment and take the collateral | **Open** |
| [M-03](#m-03-a-bid-cannot-be-withdrawn) | Medium | A bid cannot be withdrawn | Fixed |
| [M-04](#m-04-collateral-with-a-transfer-fee-leaves-the-contract-short) | Medium | Collateral with a transfer fee leaves the contract short | Fixed |
| [L-01](#low) | Low | Delisted collateral can still start a loan | Fixed |
| [L-02](#low) | Low | In the last second, both sides can act | Fixed |
| [L-03](#low) | Low | Ether sent to the contract is stuck | Fixed |
| [L-04](#low) | Low | A loan with an extreme duration can never be closed | Fixed |

**Critical:** anyone can take other users' funds. **High:** users lose funds under realistic conditions. **Medium:** users lose funds, but only with a malicious owner, a blocked address, an unusual token or a price crash. **Low:** edge cases that are unlikely or cost little.

Every finding has a test in [`Attacks.t.sol`](../test/audit/Attacks.t.sol) with the same ID in its name. The tests for fixed findings fail on the original contract and pass on the fixed one. The two tests for M-02 pass on both, because that problem is still there.

### C-01: The same collateral can be claimed again and again

[`claimCollateral`][C-01] checks who is calling and that the deadline has passed. It never checks whether the loan is still open.

**Attack.** Lend to yourself against 10 WETH of collateral, wait for the deadline, and claim 11 times. Each claim pays 9.9 WETH, and only the first one is yours. 10 WETH becomes 108.9. In the same way, a lender who was already repaid in full can take the collateral too.

**Fix.** Only an active loan can be claimed.

```diff
  require(selectedLoan.bid.lender == msg.sender, "You are not the lender of this loan");
+ require(selectedLoan.loanStatus == Library.LoanStatus.InProgress, "Loan is not in Progress");
```

### C-02: A hostile loan token makes `repayLoan` pay out many times

The borrower chooses the loan token, so it can be a contract that the attacker wrote. [`repayLoan`][C-02] calls that token before it marks the loan as repaid. The token can call `repayLoan` again while the loan still looks open, and each round pays out the collateral once more.

**Attack.** The attacker is borrower, lender and loan token at once. One call to `repayLoan` turns 10 WETH into 108.9. The same trick inside `selectBid` pays out collateral before it has arrived: an attacker who owns 1 WETH controls 100 for a moment.

**Fix.** Close the loan before any token moves, and put a reentrancy guard on every function that moves tokens. The fix for C-01 alone does not stop this attack.

```diff
+ selectedLoan.loanStatus = Library.LoanStatus.Repaid;
  IERC20(selectedLoan.loanToken).transferFrom(...);
  IERC20(selectedLoan.collateralToken).transfer(...);
- selectedLoan.loanStatus = Library.LoanStatus.Repaid;
```

### H-01: Failed token transfers count as successful

Some tokens return `false` when a transfer fails instead of reverting. The contract ignores the result of all six of its transfers ([1][H-01a], [2][H-01b], [3][H-01c], [4][H-01d]), and it cannot handle tokens that return nothing at all.

- **ZRX and BAT:** a borrower "repays" without paying, keeps the loan and gets 9.9 of 10 WETH back. A lender "lends" tokens they do not have and takes the collateral after the deadline.
- **BNB:** as collateral it goes in, but neither side, nor the owner, can ever get it out.
- **USDT:** cannot be lent or used as collateral, because the loan never starts.

[`RealTokens.t.sol`](../test/audit/RealTokens.t.sol) repeats four of these cases with the real token contracts on a fork of Ethereum mainnet.

**Fix.** Use OpenZeppelin's `SafeERC20` for every transfer.

### M-01: The owner can withdraw users' collateral

[`claimERC20`][M-01] exists to collect fees, but it can send the owner everything in the contract. One stolen owner key would cost every borrower their collateral.

**Fix.** The contract records how much collateral is locked for each token, and the owner can only withdraw what is above that. This has a cost: if a collateral token blocks a lender's address, that lender's collateral stays in the contract and the owner cannot rescue it.

### M-02: A lender can block repayment and take the collateral

**Open.** [`repayLoan`][C-02] sends the money straight to the lender. If that transfer fails, the borrower cannot repay, the deadline passes, and the lender takes the collateral. With USDC this happens when the issuer has blocked the lender's address. With a token that notifies its receiver, such as an ERC-777, a lender can refuse the payment on purpose.

It also happens the other way around. If the collateral token blocks the borrower, the contract cannot return the collateral, so the repayment fails as well.

**Recommendation.** Let the contract hold the repayment and the returned collateral until their owners withdraw them. This is not done yet because it changes the product: both sides would need one more transaction to get their money. The two `test_M02_OPEN` tests show that the problem is still there.

### M-03: A bid cannot be withdrawn

There is no way to take back [a bid][M-03], and the borrower can [accept it][M-04] until 14 days after requesting the loan. If the collateral crashes in the meantime, they can still accept the old terms and walk away with a loan worth more than the collateral. The lender's only way out is to revoke the token approval, which breaks their other bids as well.

**Fix.** Lenders can call the new `cancelBid` until their bid is selected. From day 7 on, a borrower can still accept a bid just before the cancellation goes through. A canceled bid stays in the list as an empty entry, with address 0 as its lender and an interest rate of 0. A front end has to skip those, or they look like the best offer.

### M-04: Collateral with a transfer fee leaves the contract short

If a token keeps more than 1% of every transfer, [`selectBid`][M-04] receives less than the contract later pays out. The difference comes out of other borrowers' collateral. If there is none, the loan cannot be closed by either side.

**Fix.** `selectBid` checks that the full amount has arrived.

### Low

- **L-01: Delisted collateral can still start a loan.** [`selectBid`][M-04] did not check whether the token is still approved, up to 14 days after the request. Now it does.
- **L-02: In the last second, both sides can act.** At the exact deadline, both [repaying][L-02a] and [claiming][L-02b] were allowed, so a borrower who was on time could still lose the collateral. Claims now start one second later.
- **L-03: Ether sent to the contract is stuck.** It [accepted ether][L-03] but had no way to send it out. It no longer accepts any.
- **L-04: A loan with an extreme duration can never be closed.** There was [no upper limit][L-04], so the deadline could overflow and make both repaying and claiming fail forever. The limit is now 10 years.

### Informational, not changed

- Account history is never written, although the original README counts on it ("Joe has account history"). If it is added, note that anyone can build a good record by lending to themselves.
- An absurd interest rate overflows and blocks repayment. The borrower chooses the bid, so they can avoid it.
- Repaying early still costs the interest for the full term.
- If the loan token charges a transfer fee, the borrower and the lender both receive less than agreed.
- Anyone can add any number of bids to a loan. No transaction loops over them, but `getAllBidsForProposedLoan` can get too long to read in one call.
- There are no events, ownership moves in a single step, and some fields and statuses are unused.

## How the fix was checked

| Check | Original | Fixed |
|---|---|---|
| The project's own 29 tests | All pass | All pass |
| 18 attack tests | Every attack works | No attack works |
| Fuzzing: two rules, 20,000 random calls each | Both broken within seconds | Both hold |
| Proof: after a payout, a second repayment or claim pays nothing | Counterexample found | Proven |
| Proof: the contract always holds the collateral of every active loan | False, see C-01 | Proven |

**The project's own tests** did not compile at the reviewed commit ("Stack too deep"). Two variables in one test were inlined to fix that, and the imports were changed so that the same tests run against both versions. What they check is unchanged.

**Fuzzing** ([`Solvency.t.sol`](../test/audit/Solvency.t.sol)). Random users, amounts, durations and timing, plus a loan token that calls back into the contract. With 10 different random seeds, it broke the original contract 10 times.

**Proofs** ([`Proofs.t.sol`](../test/audit/Proofs.t.sol)). A fuzzer tries random values. [Halmos](https://github.com/a16z/halmos) covers all of them at once. The main proof works by induction: start from any state in which the contract holds enough collateral, not only the states a test can reach. Let anyone, the owner included, call any function with any arguments at any time, while the loan token calls back into the contract. The contract still holds enough. That is also true at deployment, so it stays true after any series of calls. The collateral token in the proof behaves like WETH, which lets everyone move their own tokens without an approval. A loan lent by the marketplace itself would therefore be paid out of the pool, so one of the proofs shows that this can never happen.

**Checking the checks.** Each protection was taken out on its own, 25 changes in all. The tests or the fuzzer caught 21, and the proofs caught one more. The other 3 are harmless: every proof still passes, because a second protection does the same job or the loan keeps its own copy of the bid.

**Slither** found the ignored transfer results, the stuck ether and the `repayLoan` half of C-02. It did not find C-01 or M-01. On the fixed contract it still shows 4 high warnings and 1 medium one, and none of them is a problem. Three are about taking tokens from the lender or the borrower, which is how a loan starts and ends. The other two are about the exact-amount check from M-04, which runs behind the reentrancy guard.

## Limits

- The proofs assume that the collateral is a standard ERC20 such as WETH, and that a hostile loan token calls back once per call. The owner should not approve tokens whose balances can shrink on their own, that charge the sender an extra fee, or that can also be moved through a second address.
- There is no price feed and no liquidation. If the collateral falls below the value of the loan, the borrower can walk away. That is how the product is designed, and lenders have to price it in.

[orig]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol
[lib]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/libraries/Library.sol
[C-01]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L178-L187
[C-02]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L165-L171
[H-01a]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L151-L152
[H-01b]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L166-L169
[H-01c]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L186
[H-01d]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L196
[M-01]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L195-L197
[M-03]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L111-L128
[M-04]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L136-L153
[L-02a]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L162
[L-02b]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L181
[L-03]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L27
[L-04]: https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place/blob/c86cb29f857368aeb0590381b0157901785d471f/src/LoanMarketPlace.sol#L82
