# Deployment

## Preconditions

Do not deploy with real funds until:

- Unit, fuzz, invariant and static-analysis gates pass at the release commit.
- An independent smart-contract audit has been completed and remediated.
- The canonical USDG address, bytecode and six-decimal metadata are verified
  against the official Robinhood Chain registry.
- Safe owners, threshold and hardware-backed authentication are confirmed.
- Gateway, attestor and treasury addresses are controlled by separate
  production identities.
- Incident response, pause, dispute and key-loss drills are complete.

## Required inputs

The deployment script reads:

| Variable | Meaning |
| --- | --- |
| `PRISM_ADMIN_SAFE` | Safe that owns the timelock and resolves disputes |
| `PRISM_GATEWAY_SIGNER` | Address permitted to start and close metered access |
| `PRISM_ATTESTOR_ADDRESS` | EIP-712 settlement attestor address |
| `PRISM_TREASURY_SAFE` | Protocol-fee and slashing treasury |

The broadcasting key is provided through Foundry's standard deployment
configuration and must not be stored in this repository or shell history.

## Procedure

1. Create a release commit and record its full hash.
2. Run `./scripts/validate.sh` in a clean checkout.
3. Simulate the deployment against a pinned Robinhood-compatible fork.
4. Review constructor arguments and deterministic compiled bytecode.
5. Broadcast `script/Deploy.s.sol:Deploy` with the escrow left paused.
6. Confirm registry ownership, escrow binding and every immutable address.
7. Publish contract addresses, ABI files, runtime bytecode hashes, chain ID,
   deployment transaction hashes and release commit.
8. Complete a capped real-hardware canary before scheduling unpause.

Routine changes must pass through `AdminTimelockV1`. Emergency pause remains
immediate. Unpausing is a routine configuration action and must not bypass the
delay.
