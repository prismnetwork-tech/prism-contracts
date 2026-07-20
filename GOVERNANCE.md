# Governance

Prism Network maintainers steward these contracts through public design
proposals and reviewed pull requests.

Material contract changes require:

- A written threat and migration analysis.
- Unit, fuzz and invariant evidence.
- Review from two maintainers when at least two are active.
- A new versioned contract deployment rather than proxy upgrades.

Production configuration is controlled onchain through a Safe and a minimum
48-hour timelock. Repository maintainers do not receive unilateral production
authority by virtue of GitHub access.
