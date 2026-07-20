# Prism Contracts

[![Validate](https://github.com/prismnetwork-tech/prism-contracts/actions/workflows/validate.yml/badge.svg)](https://github.com/prismnetwork-tech/prism-contracts/actions/workflows/validate.yml)
[![OpenSSF Scorecard](https://api.securityscorecards.dev/projects/github.com/prismnetwork-tech/prism-contracts/badge)](https://securityscorecards.dev/viewer/?uri=github.com/prismnetwork-tech/prism-contracts)
[![License](https://img.shields.io/badge/license-Apache--2.0-ccff00)](LICENSE)

Non-upgradeable USDG bonding and metered GPU lease contracts for Prism Network.

## Status

The contracts are unaudited, pre-production software. No deployment in this
repository is represented as production-ready, source-verified or safe for
funded public use.

## Contracts

| Contract | Responsibility |
| --- | --- |
| `NodeRegistryV1` | Device-bound node registration, supplier bond custody, rates, lifecycle status and bounded slashing |
| `LeaseEscrowV1` | Escrow funding, access timing, metered settlement, disputes, refunds and fee distribution |
| `AdminTimelockV1` | Minimum 48-hour delay for routine administrative calls |

`LeaseEscrowV1` launches paused and enforces:

- Maximum escrow of 50 USDG per lease.
- Maximum duration of six hours.
- Maximum 25 concurrent leases.
- One active lease per node.
- Ten-minute provisioning timeout.
- Twenty-four-hour settlement dispute window.
- Ten-percent protocol fee and ninety-percent supplier payment.

`NodeRegistryV1` requires a bond equal to the greater of 100 USDG or 24 hours
at the advertised gross rate.

## Test

Foundry 1.5.1 and Solidity 0.8.30 are required.

```sh
./scripts/validate.sh
```

The validation gate runs formatting, compilation, unit tests, fuzz tests,
invariants, Slither when Docker is available, and repository hygiene checks.

## Deploy

The mainnet script pins the canonical Robinhood Chain USDG address and refuses
deployment if bytecode or six-decimal metadata is absent. It requires separate
Safe, gateway, attestor and treasury addresses.

Read [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) before running a deployment.
Deployment addresses and bytecode hashes belong in a signed release manifest;
they must not be inferred from local broadcast output.

## Security

The receipt and settlement model proves that these contracts emitted an event
and accepted an attestor-signed proposal. It does not independently prove
honest GPU execution, trustworthy suppliers or correct offchain metering.

Report vulnerabilities according to [`SECURITY.md`](SECURITY.md).

## License

Code and documentation are licensed under the
[Apache License 2.0](LICENSE). The Prism Network name and visual identity are
governed separately.
