# Changelog

## [Unreleased]

- Require a frozen bond before a slash, and give the emergency role a per-node
  freeze that stops a node selling without moving funds.
- Expire scheduled administrative operations 14 days after they ripen, restrict
  execution to the administrator and reject targets with no code.
- Replace the emergency refund with permissionless timeouts: anyone can close
  an expired access window, refund an unattested lease after 24 hours and
  settle an unanswered dispute on the contested proposal after three days.
- Bound an emergency halt to seven days and make every role address, including
  both administrators, replaceable through the timelock.
- Let the registry recognize several escrow contracts so a replacement can be
  phased in.
- Deploy the emergency and dispute-resolver roles to addresses outside the Safe
  that governs the timelock, and refuse a deployment that reuses one.
- Refuse a deployment aimed at the wrong chain, a settlement token that is not
  six decimals, or a Robinhood Chain administrator with no code, and read the
  finished topology back before broadcasting.
- Add `docs/v2-migration.md`: role custody, deployment verification, the
  timelock procedure, the cutover and rollback plans, and the weaknesses that
  remain.

## [0.1.0] - 2026-07-20

- Add non-upgradeable node registry, lease escrow and administration timelock.
- Add EIP-712 device enrollment and settlement authorization.
- Add unit, fuzz and invariant coverage for bonds, caps, conservation,
  disputes, pausing, replays and settlement.
