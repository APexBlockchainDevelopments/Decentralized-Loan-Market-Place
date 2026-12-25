# Decentralized Loan Marketplace

A lending contract in Solidity without a bank or a price feed. Borrowers put up collateral and ask for a loan with a fixed term, and lenders compete on the interest rate.

**All 29 of its original tests passed while anyone could drain it.** The [security review](audit/REPORT.md) finds 11 problems, two of them critical, fixes 10 of them, and proves that the fixed contract always holds the collateral of every active loan, as long as that collateral is a standard ERC20 token.

| Check | Original | Fixed |
|---|---|---|
| The project's own 29 tests | All pass | All pass |
| [18 attack tests](test/audit/Attacks.t.sol) | Every attack works | No attack works |
| [Fuzzing](test/audit/Solvency.t.sol): two rules, 20,000 random calls each | Both broken within seconds | Both hold |
| [Proof](test/audit/Proofs.t.sol): after a payout, a second repayment or claim pays nothing | Counterexample found | Proven |
| [Proof](test/audit/Proofs.t.sol): the contract always holds the collateral of every active loan | False | Proven for standard ERC20 collateral |

## How it works

1. **Request.** A borrower calls `submitLoanRequest` with the loan token, the amount, the duration and the collateral.
2. **Bid.** For 7 days, lenders offer an interest rate with `createBid`. They can take a bid back with `cancelBid`.
3. **Start.** In the 7 days after that, the borrower picks a bid with `selectBid`. The loan goes to the borrower and the collateral goes into the contract.
4. **End.** The borrower repays in time with `repayLoan` and gets the collateral back. Otherwise the lender takes it with `claimCollateral`. Either way, 1% of the collateral stays behind as a fee.

## Run it

You need [Foundry](https://getfoundry.sh), and for the proofs [Halmos](https://github.com/a16z/halmos) 0.3.3 (`uv tool install halmos==0.3.3`).

```bash
git clone --depth 1 https://github.com/APexBlockchainDevelopments/Decentralized-Loan-Market-Place
cd Decentralized-Loan-Market-Place
git submodule update --init --depth 1

forge test                              # tests, attacks and fuzzing against the fixed contract
halmos --contract Proofs                # the proofs, about 3 minutes

# The same against the original contract. Its own 29 tests pass there too.
# The attacks, the fuzzing and the first proof fail, and most messages show the loss.
FOUNDRY_PROFILE=original forge test
FOUNDRY_PROFILE=original halmos --forge-build-out out-original --contract Proofs --function check_collateral
```

## Status

One medium issue is [still open](audit/REPORT.md#m-02-a-lender-can-block-repayment-and-take-the-collateral), and there has been no independent audit. Do not use this contract with real money.
