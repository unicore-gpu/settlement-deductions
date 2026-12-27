# Settlement Deductions

A draft ERC (ERC-8492) and reference implementation for withholding part of an escrowed
payment (a tax, a referral fee, a loan repayment) at the moment it is paid out, without
the escrow knowing any of the rules and without ever blocking the payment.

```
payout 100
 ├─ tax 1%        → treasury   1
 ├─ referral 2%   → referrer   2
 ├─ repayment     → lender    30
 └─ payee                     67
```

The escrow names one **deduction policy** for its lifetime and asks it one question at
every payout: how much of this payment do you take? It pays the payee the rest and credits
the amount taken to the policy, which divides it among its recipients. A failing or
misbehaving policy is skipped and the payee is paid in full.

The specification is in [ERC-draft.md](ERC-draft.md). Status: **Draft**, submitted to
[ethereum/ERCs](https://github.com/ethereum/ERCs) (pull request below).

## Contents

| Path | What it is |
|---|---|
| `src/interfaces/ISettlementDeductions.sol` | The policy interface, the escrow's credit interface (`ISettlementCredit`) and `ISettlementVault`, which says where each task's funds leave from |
| `src/interfaces/ISettlementDeductionPolicy.sol` | The optional reference-policy profile |
| `src/interfaces/ITaxSchedule.sol` | A tax schedule the reference policy reads at task creation |
| `src/SettlementDeductionPolicy.sol` | Reference policy: tax locked per task, payee-made assignments only their recipient can release or transfer, one cap, permissionless claims |
| `src/examples/ExampleEscrow.sol` | The smallest escrow meeting the escrow requirements, with partial payouts and refunds (illustration only) |
| `test/` | Foundry unit, fuzz and invariant tests: every normative rule, the worked example, cap carry-over, partial payouts, refunds, release, transfer of an assignment, withdrawal by third parties, failing, starved and noisy policies, payees that refuse payment, no storage created at payout, re-entry, interface identifiers. They pass under the current gas schedule and under EIP-8037/8038 (`forge test --evm-version amsterdam`) |

A copy of ERC-8414's reference implementation with the escrow side built in is at
[garyyang-finchip/task-token-standard#7](https://github.com/garyyang-finchip/task-token-standard/pull/7), kept open as
a reference. With a policy set, it does not conform to ERC-8414.

## Build and test

Requires [Foundry](https://book.getfoundry.sh/).

```sh
git clone --recursive https://github.com/unicore-gpu/settlement-deductions
cd settlement-deductions
forge test
```

## Status and warnings

This is a draft standard. The interfaces may change during discussion. The code has not
been audited; do not use it to hold real funds.

Discussion: [Ethereum Magicians](https://ethereum-magicians.org/t/erc-8492-settlement-deductions-for-task-escrows/30323).

Pull request: [ethereum/ERCs#2157](https://github.com/ethereum/ERCs/pull/2157).

## License

[CC0 1.0](LICENSE).
