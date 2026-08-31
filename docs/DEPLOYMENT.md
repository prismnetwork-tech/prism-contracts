# Deployment

This document states the preconditions and the shape of a deployment.
[`v2-migration.md`](v2-migration.md) is the operator runbook: role custody,
verification commands, the timelock procedure, migration and rollback.

## Preconditions

Do not deploy with real funds until:

- Unit, fuzz, invariant and static-analysis gates pass at the release commit.
- An independent smart-contract audit has been completed and remediated.
- The canonical USDG address, bytecode and six-decimal metadata are verified
  against the official Robinhood Chain registry.
- Safe owners, threshold and hardware-backed authentication are confirmed.
- The Safe, gateway, attestor, treasury, emergency and dispute-resolver
  addresses are controlled by separate production identities. The deployment
  script refuses to run if any two of them match.
- Incident response, halt, bond-freeze, dispute and key-rotation drills are
  complete.

## Required inputs

The deployment script reads:

| Variable | Meaning |
| --- | --- |
| `PRISM_CHAIN_ID` | Chain the operator intends to deploy to |
| `PRISM_ADMIN_SAFE` | Safe that governs the timelock and every delayed action |
| `PRISM_GATEWAY_SIGNER` | Address permitted to start and close metered access |
| `PRISM_ATTESTOR_ADDRESS` | EIP-712 settlement attestor address |
| `PRISM_TREASURY_SAFE` | Protocol-fee and slashing treasury |
| `PRISM_EMERGENCY_SAFE` | Address that halts new leases and freezes a bond |
| `PRISM_DISPUTE_RESOLVER` | Address that settles a contested lease |
| `PRISM_SETTLEMENT_TOKEN` | Settlement token, on chains other than Robinhood Chain |

Robinhood Chain pins the canonical USDG address in the source and ignores
`PRISM_SETTLEMENT_TOKEN`, so a rehearsal variable left in the environment
cannot redirect a production deployment. Every other chain has to name its
token, which is then held to the same code and six-decimal checks.

The broadcasting key is provided through Foundry's standard deployment
configuration and must not be stored in this repository or shell history.

## Procedure

1. Create a release commit and record its full hash.
2. Run `./scripts/validate.sh` in a clean checkout.
3. Simulate the deployment against a pinned Robinhood-compatible fork.
4. Review constructor arguments and deterministic compiled bytecode.
5. Broadcast `script/Deploy.s.sol:Deploy` with the escrow left paused. The
   script refuses a chain it was not aimed at, a reused role address and a
   settlement token that is not six decimals, and it reads the finished
   topology back before the run is allowed to broadcast.
6. Confirm registry ownership, escrow authorization and every role address
   independently, against the transaction receipts rather than local broadcast
   output.
7. Publish contract addresses, ABI files, runtime bytecode hashes, chain ID,
   deployment transaction hashes and release commit.
8. Complete a capped real-hardware canary before scheduling the resume.

## Powers

Routine changes pass through `AdminTimelockV1`, which publishes the full
calldata on schedule, waits 48 hours and expires the operation 14 days after it
ripens. Resuming the market is a routine change and must not bypass the delay.

Halting new leases and freezing a node's bond are immediate. Neither moves
funds, both are held by `PRISM_EMERGENCY_SAFE`, and a halt lapses after seven
days on its own.

A slash is a delayed action taken against a frozen bond. Freeze the bond first,
then schedule the slash, then execute it inside the seven-day freeze window; a
slash against an unfrozen bond reverts, because the operator would have been
free to withdraw during the notice period.

## Migration

The registry recognizes a set of escrow contracts rather than one, so a
replacement escrow can be phased in without touching a node registration or a
bond. Registry ownership and escrow administration can each be handed to a
replacement timelock; both refuse an address with no code, and the escrow
requires the incoming administrator to accept the role before it takes effect.

[`v2-migration.md`](v2-migration.md) has the cutover sequence, what happens to
in-flight leases, the rollback plan and the weaknesses that remain.
