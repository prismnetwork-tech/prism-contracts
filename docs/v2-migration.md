# V2 deployment and migration

This is the operator runbook for the second generation of the Prism onchain
contracts. It covers who holds which key, how the deployment is performed and
checked, how a routine change is made, what the emergency roles can and cannot
do, how to move from an earlier deployment, and how to back out.

Read [`DEPLOYMENT.md`](DEPLOYMENT.md) first. That document states the
preconditions. This one states the procedure.

## What V2 changes

Routine administration is behind an enforced 48-hour delay. Every configuration
change is published in full when it is scheduled, waits two days, and can then
be executed within a 14-day window. There is no path that shortens the delay
for an operator who follows the topology below.

Two powers stay immediate because a two-day delay makes them useless: halting
the market, and freezing one node's bond. Neither can move a single unit of
anyone's money.

A third role settles a contested lease. It can change who gets paid, within
the metered runtime and the deposit already escrowed, and it acts without
delay. It is the only immediate role that touches a balance, so this document
keeps it separate from the emergency role throughout.

The escrow no longer has an administrative close. Every lease reaches a
terminal state on its own timers, and any address can drive it there.

### On the name

The contracts are named `NodeRegistryV1`, `LeaseEscrowV1` and
`AdminTimelockV1`. Those names are unchanged, and no contract built from this
repository has been deployed, so the first deployment of these names is this
one. "V2" is the second generation of the Prism deployment, not a second
revision of these contract names.

## Roles

Seven addresses matter. Four of them send transactions that change state: the
Safe, the emergency address, the dispute resolver and the gateway. The attestor
signs offchain and the treasury only receives.

| Role | Address | Can do | Delay |
| --- | --- | --- | --- |
| Timelock administrator | `PRISM_ADMIN_SAFE` | Schedule, cancel and execute every routine call against the registry and the escrow | 48 hours, then a 14-day window |
| Registry owner | `AdminTimelockV1` | `setEscrow`, `setSuspended`, `setTreasury`, `setGuardian`, `transferOwnership`, `slash`, `releaseBond` | Through the timelock |
| Escrow administrator | `AdminTimelockV1` | `unpause`, `setGateway`, `setAttestor`, `setTreasury`, `setEmergencyAdmin`, `setDisputeResolver`, `setAdmin` | Through the timelock |
| Emergency | `PRISM_EMERGENCY_SAFE` | `escrow.pause`, `registry.freezeBond`, `registry.releaseBond` | None |
| Dispute resolver | `PRISM_DISPUTE_RESOLVER` | `escrow.resolveDispute` on a contested lease | None |
| Gateway | `PRISM_GATEWAY_SIGNER` | `startAccess`, `closeAccess` | None |
| Attestor | `PRISM_ATTESTOR_ADDRESS` | Signs EIP-712 settlement proposals offchain. Holds no onchain authority | None |
| Treasury | `PRISM_TREASURY_SAFE` | Receives protocol fees and slashed bond. Holds no authority | None |

The registry owner and the escrow administrator are both the timelock contract,
so in practice `PRISM_ADMIN_SAFE` is the only human-held key with routine
authority, and it always waits two days.

The deploying key holds nothing once the script finishes. It creates the three
contracts, authorizes the escrow on the registry, hands registry ownership to
the timelock, and is then an ordinary address.

### Who should hold each key

`PRISM_ADMIN_SAFE` is a Safe with hardware-backed signers and a threshold above
one. Signers should be separate people. On Robinhood Chain the deployment
script refuses an address with no code here, so this cannot silently become a
single key in production.

`PRISM_EMERGENCY_SAFE` has to act in minutes, so it can be a single
hardware-backed key or a 1-of-N Safe held by whoever is on call. It cannot move
funds, so the cost of losing it is a recurring seven-day halt and per-node
freezes until it is rotated out, not a loss.

`PRISM_DISPUTE_RESOLVER` decides money. Give it a threshold and give it to
whoever owns customer outcomes, not to the on-call rotation.

`PRISM_GATEWAY_SIGNER` and `PRISM_ATTESTOR_ADDRESS` are service keys held by
the control plane. Both are hot by necessity and both are rotatable in 48
hours. A stolen attestor key can sign settlements up to the metered runtime and
the deposit already escrowed. It cannot exceed either, and it cannot reach a
lease that has finalized.

`PRISM_TREASURY_SAFE` is a receiving address. It should have no operational
key at all.

No two of the six configured role addresses may match. The deployment script
checks that and aborts. It compares addresses, not the people behind them: two
Safes with identical owners will pass, and that is on the operator to avoid.

## Deployment

### Inputs

`script/Deploy.s.sol` reads eight environment variables.

| Variable | Meaning |
| --- | --- |
| `PRISM_CHAIN_ID` | The chain the operator intends to deploy to |
| `PRISM_ADMIN_SAFE` | Safe that governs the timelock |
| `PRISM_GATEWAY_SIGNER` | Address permitted to start and close metered access |
| `PRISM_ATTESTOR_ADDRESS` | EIP-712 settlement attestor |
| `PRISM_TREASURY_SAFE` | Protocol-fee and slashing treasury |
| `PRISM_EMERGENCY_SAFE` | Address that halts the market and freezes a bond |
| `PRISM_DISPUTE_RESOLVER` | Address that settles a contested lease |
| `PRISM_SETTLEMENT_TOKEN` | Settlement token, on chains other than Robinhood Chain only |

On Robinhood Chain (4663) the settlement token is the canonical USDG address
pinned in the source. `PRISM_SETTLEMENT_TOKEN` is read only on other chains and
is ignored on 4663, so a rehearsal variable left in the environment cannot
redirect a production deployment. Either way the token must have code and must
report six decimals.

The broadcasting key comes from Foundry's standard deployment configuration.
Use `--ledger` or a keystore account. Do not put it in the environment or in
shell history.

### What the script refuses

The run reverts, before anything is broadcast, if:

- `block.chainid` is not `PRISM_CHAIN_ID`;
- any role address is zero, or any two of them match;
- on chain 4663, `PRISM_ADMIN_SAFE` has no code;
- the settlement token has no code or does not report six decimals;
- the finished topology is not the one this document describes.

That last check is the important one. After the constructors and the ownership
transfer, the script reads back every role, both owners, the token on both
contracts, and the paused flag, and reverts if any of them is wrong. Because
`forge script` simulates the whole run before it broadcasts, a half-wired
deployment fails in simulation and never reaches a chain.
`test/Deploy.t.sol` exercises each of these refusals and the one configuration
that is allowed through.

### Sequence

1. Cut a release commit and record its full hash.
2. Run `./scripts/validate.sh` in a clean checkout.
3. Simulate against a pinned fork of the target chain, without `--broadcast`,
   and read the trace.
4. Precompute the three addresses from the deployer's next nonce, so they can
   be published before the deployment lands. The script creates the timelock
   first, then the registry, then the escrow:

   ```sh
   cast compute-address $DEPLOYER --nonce $N       # AdminTimelockV1
   cast compute-address $DEPLOYER --nonce $((N+1)) # NodeRegistryV1
   cast compute-address $DEPLOYER --nonce $((N+2)) # LeaseEscrowV1
   ```

5. Broadcast:

   ```sh
   forge script script/Deploy.s.sol:Deploy \
     --rpc-url "$RPC" --ledger --sender "$DEPLOYER" --broadcast
   ```

6. Verify the deployed state from a second machine, against the addresses in
   the receipt rather than the ones in the local broadcast file.
7. Publish addresses, ABI files, runtime bytecode hashes, chain ID,
   deployment transaction hashes, constructor arguments and the release commit.
8. Run a capped canary on real hardware before scheduling the resume.

The escrow launches halted. `createLease` reverts until the resume executes,
which is itself a routine change and waits the full 48 hours.

### Verification

Constructor arguments, for source verification and for the release manifest:

```sh
cast abi-encode "constructor(address)" "$ADMIN_SAFE"
cast abi-encode "constructor(address,address,address)" \
  "$USDG" "$TREASURY" "$EMERGENCY"
cast abi-encode "constructor(address,address,address,address,address,address,address,address)" \
  "$USDG" "$REGISTRY" "$TIMELOCK" "$GATEWAY" "$ATTESTOR" "$TREASURY" "$EMERGENCY" "$RESOLVER"
```

Deployed state. Every line has one expected answer:

```sh
cast call "$TIMELOCK" "admin()(address)"                  # PRISM_ADMIN_SAFE
cast call "$TIMELOCK" "pendingAdmin()(address)"           # zero
cast call "$TIMELOCK" "MIN_DELAY()(uint64)"               # 172800
cast call "$TIMELOCK" "GRACE_PERIOD()(uint64)"            # 1209600

cast call "$REGISTRY" "owner()(address)"                  # TIMELOCK
cast call "$REGISTRY" "guardian()(address)"               # PRISM_EMERGENCY_SAFE
cast call "$REGISTRY" "treasury()(address)"               # PRISM_TREASURY_SAFE
cast call "$REGISTRY" "usd()(address)"                    # USDG
cast call "$REGISTRY" "escrows(address)(bool)" "$ESCROW"  # true

cast call "$ESCROW" "admin()(address)"                    # TIMELOCK
cast call "$ESCROW" "pendingAdmin()(address)"             # zero
cast call "$ESCROW" "paused()(bool)"                      # true
cast call "$ESCROW" "nodeRegistry()(address)"             # REGISTRY
cast call "$ESCROW" "usd()(address)"                      # USDG
cast call "$ESCROW" "gateway()(address)"                  # PRISM_GATEWAY_SIGNER
cast call "$ESCROW" "attestor()(address)"                 # PRISM_ATTESTOR_ADDRESS
cast call "$ESCROW" "treasury()(address)"                 # PRISM_TREASURY_SAFE
cast call "$ESCROW" "emergencyAdmin()(address)"           # PRISM_EMERGENCY_SAFE
cast call "$ESCROW" "disputeResolver()(address)"          # PRISM_DISPUTE_RESOLVER
```

Then confirm that the deploying key kept nothing. Each of these must revert:

```sh
cast call "$ESCROW"   "unpause()"                    --from "$DEPLOYER"
cast call "$REGISTRY" "setEscrow(address,bool)" "$DEPLOYER" true --from "$DEPLOYER"
```

Runtime bytecode, compared against a build of the release commit with the
compiler settings in `foundry.toml`:

```sh
cast code "$ESCROW" | cast keccak
jq -r '.deployedBytecode.object' out/LeaseEscrowV1.sol/LeaseEscrowV1.json | cast keccak
```

These match only for a build from the same sources with the same settings. The
compiler embeds a metadata hash, so a build from a different checkout of the
same commit will still match, and a build with different optimizer settings
will not.

## Making a routine change

Every routine change is the same four arguments, used twice: `target`, `value`,
`data`, `salt`. Rotating the gateway is the worked example.

**Prepare.** `value` is always `0`. The timelock has no way to accept native
value through an ordinary transfer, so an operation carrying value can be
scheduled and then fails when it is executed.

```sh
DATA=$(cast calldata "setGateway(address)" "$NEW_GATEWAY")
SALT=$(cast keccak "prism/gateway-rotation/2026-09-03")
cast call "$TIMELOCK" "hashOperation(address,uint256,bytes,bytes32)(bytes32)" \
  "$ESCROW" 0 "$DATA" "$SALT"
```

Choose a salt that has never been used with this call. An operation is
identified by all four arguments together, and executing one marks that
combination permanently, so the same change cannot be made twice with the same
salt. Rescheduling it reverts `AlreadyExecuted()`. That is a safe failure, but
it happens at the moment you needed the change, so a salt naming the intent and
the date is worth the keystrokes.

**Simulate.** A failing inner call reverts `execute` with `CallFailed()` and
loses the underlying reason, so check the call before it is scheduled:

```sh
cast call "$ESCROW" "setGateway(address)" "$NEW_GATEWAY" --from "$TIMELOCK"
```

**Schedule.** From the Safe, call `schedule(target, value, data, salt)`. This
emits `OperationScheduled(operationId, target, value, data, executeAfter)` with
the complete calldata, and writes `operations[operationId].executeAfter`.

**Publish.** Post the operation ID, the decoded call and the `executeAfter`
timestamp. Anyone can check all three against the chain:

```sh
cast logs --address "$TIMELOCK" \
  "OperationScheduled(bytes32,address,uint256,bytes,uint64)"
cast call "$TIMELOCK" "operations(bytes32)(uint64,bool)" "$OPERATION_ID"
```

**Wait.** Nothing changes on the registry or the escrow until execution. A
scheduled operation is notice, not a pending state change. Executing one second
early reverts `NotReady()`.

**Execute.** From the same Safe, call `execute(target, value, data, salt)` with
the identical four arguments. Only the administrator can execute. A ripe
operation does nothing on its own, and no third party can fire it.

**Or let it lapse.** The window closes 14 days after the operation ripens,
inclusive of the final second. After that `execute` reverts
`OperationExpired()` and the change must be scheduled again for a fresh 48
hours. That bound exists so that notice given to the market is contemporaneous
with the change, rather than banked months in advance.

**Cancelling.** From the Safe, `cancel(operationId)` before execution erases
the operation. The salt becomes reusable, and rescheduling starts a new 48
hours.

Two failure modes are worth knowing before you need them. A target with no code
reverts `TargetNotContract()` without consuming the operation, so a
mistyped address costs nothing. A target that reverts leaves the operation
intact and executable, so a change that fails on a transient condition can be
retried inside the window without rescheduling.

`MIN_DELAY` and `GRACE_PERIOD` are compile-time constants. Nothing onchain can
shorten either.

## Emergency powers

This section is written to be published as-is.

**What they can do.**

Halt the market. One transaction from the emergency address stops new leases
and stops a funded lease from starting. It takes effect immediately and lapses
on its own after seven days.

Freeze one node's bond. One transaction stops that node taking new work and
holds its bond in place for seven days, so that a slash has something to land
on after its two days of notice. It can be cleared early.

Settle a contested lease. The dispute resolver can set the billed seconds on a
lease the renter has contested, bounded by the runtime the contract actually
observed and by the deposit already escrowed.

**What they cannot do.**

Move money. A halt and a freeze touch no balance. Neither role can take a
deposit, a bond or a fee.

Block a lease that is already funded. A halt stops a funded lease from
starting, and that lease can then be refunded in full by its renter, or by any
address ten minutes after it was funded. It does not stop settlement, disputes,
refunds, force-closes or bond withdrawals. Every deposit follows the lease
rules whether the market is open or halted.

Reopen the market. Resuming is a routine change and waits the full 48 hours.

Slash. A slash is a delayed action taken by the timelock, and it fails unless
the bond is frozen at the moment it executes. Slashing a bond the operator was
free to withdraw during the notice period proves nothing, so the contract
refuses it.

Change any address. Every role rotation, including the emergency address
itself and the dispute resolver, goes through the 48-hour delay.

Exceed the metered runtime or the deposit when resolving a dispute. And a
resolver that never answers cannot hold a deposit: after three days any address
can settle the dispute on the attestor-signed proposal the renter contested.

**What a leaked emergency key costs.** Each halt and each freeze lasts seven
days, and the key can re-arm both as soon as the previous window lapses, so in
practice it can keep the market closed and a node idle until it is rotated out.
Rotation is one 48-hour operation. It cannot take anything.

## Migration

V2 is a new deployment. The contracts are not upgradeable and hold no
migration entry point, so no state moves automatically.

### If a predecessor deployment is live

Treat V2 as a parallel deployment that is phased in, not as a replacement that
switches over. Nothing about the old deployment is touched by deploying V2.
The steps below assume the predecessor is built from the previous revision of
this repository. A predecessor from another codebase needs its own drain plan,
written against its own rules.

**Moves:** nothing onchain.

**Does not move:** node registrations, posted bonds, lease history, enrollment
nonces, used client references, and EIP-712 domains. The domain separator binds
to the contract address, so every signature is scoped to exactly one deployment
and none can be replayed against the other. This is deliberate.

**Providers must:** enroll each node again on the new registry with a fresh
device-binding signature, and post a fresh bond. Enrollment nonces start at
zero on the new registry. Once the node's last lease on the old escrow has
closed, retire it there and withdraw the old bond.

**Renters must:** point their client at the new escrow address after cutover.
Nothing else. A lease funded on the old deployment settles on the old
deployment under the old rules.

**Integrators reading the chain must** take the new ABI. Against the last
published interface, `NodeRegistryV1`'s constructor takes a guardian,
`registry.escrow()` is now `registry.escrows(address)`, the `Node` struct gained
`frozenUntil`, `LeaseEscrowV1.adminClose` is gone, and `paused` is now a view
over a `pausedUntil` timestamp rather than a stored flag.

### Cutover

1. Deploy V2 halted. Publish addresses, ABIs, bytecode hashes, chain ID,
   transaction hashes and the release commit.
2. Schedule the resume. This is the public notice, and it is two days long.
3. During those two days: providers enroll and bond on the new registry; the
   control plane is configured with both sets of addresses; new leases stop
   being routed to the old escrow.
4. Execute the resume. Route all new leases to V2.
5. Let the old deployment drain. Every lease there reaches a terminal state
   without an operator.
6. When the old escrow holds no open lease, providers retire their old nodes
   and withdraw their old bonds.

### In-flight leases

Nothing in flight is cancelled, migrated or touched. On V2 rules, any address
can drive any lease to a terminal state, and the longest path is bounded:

| State at cutover | Who ends it | When |
| --- | --- | --- |
| Funded, never started | The renter, or anyone | Immediately, or 10 minutes after funding |
| Active, gateway silent | Anyone, via `forceClose` | Once the leased duration has elapsed |
| Access closed, attestor silent | Anyone, via `expireSettlement` | 24 hours later, full refund |
| Settlement proposed | Anyone, via `finalize` | 5 minutes after the proposal |
| Disputed | The resolver, or anyone via `expireDispute` | Immediately, or 3 days after the proposal |

The worst case is a lease that runs its full six hours, is force-closed, is
attested at the last moment before the 24-hour timeout, and is then disputed.
That lease terminates about four and a half days after it was funded, with no
key involved.

### Migrating the escrow without moving the registry

The registry recognizes a set of authorized escrows rather than one, which
makes an escrow-only replacement possible without touching a single node
registration or bond:

1. Authorize the replacement: `registry.setEscrow(newEscrow, true)`, through
   the timelock.
2. Resume the replacement: `newEscrow.unpause()`, through the timelock.
3. Point the gateway at the replacement and route new leases there.
4. Let the outgoing escrow settle the leases it still holds.
5. Deauthorize it: `registry.setEscrow(oldEscrow, false)`, through the
   timelock.

Both escrows are authorized at once, so no node has to sit idle during the
switch. A single node still carries at most one lease at a time, whichever
escrow is holding it. Registry state has no equivalent path: bonds and
enrollments cannot be moved, so replacing the registry means providers withdraw
and enroll again.

## Rollback

### Before the resume executes

No funds are at risk and there is nothing onchain to undo. Cancel the scheduled
resume with `cancel(operationId)`. The market never opens. Redeploy from a
corrected commit at new addresses and leave the first deployment inert.

### After the resume, with a defect found

1. **Halt.** One transaction from the emergency address, no delay. New leases
   stop. Money already in escrow is untouched and keeps following the lease
   rules.
2. **Decide within seven days.** The halt lapses on its own. Keeping the market
   closed longer means either halting again each time it lapses, which leaves a
   short window open around the lapse, or suspending each node through the
   timelock with `setSuspended`, which is durable but costs 48 hours and one
   operation per node. There is no permanent kill switch. That limit on the
   emergency role is deliberate.
3. **Drain.** Every open lease terminates on its own timers within about four
   and a half days. No administrative action moves money, and none is needed.
4. **Release providers.** Clear any freeze with `releaseBond`. Once a node has
   no active lease, its operator can retire it and withdraw the bond.
5. **Repoint.** Route the control plane back to the previous deployment if one
   exists, or stop routing entirely.
6. **Replace.** If the defect is in the escrow, follow the escrow-only
   migration above: the registry, the bonds and the enrollments all stay. If it
   is in the registry, providers withdraw and enroll again on a new one.

### What cannot be rolled back

A slash that executed. The funds are at the treasury, and returning them is a
treasury decision, not a contract one.

A lease that finalized or refunded.

An executed operation's salt. It is spent permanently.

Ownership handed to a contract that cannot pass it on. `transferOwnership`
requires the destination to have code, but it does not and cannot verify that
the destination will ever transfer it again. Check the successor before
scheduling.

## Known weaknesses

Stated plainly. A runbook that oversells is worse than none.

**These contracts are unaudited.** No external audit has been performed. That
is the single largest risk in this document and no procedure below compensates
for it.

**A hostile administrator can still escape the delay in two days.** The
registry and the escrow both refuse to hand administration to an address with
no code, which stops the obvious move of handing control to a plain key. A
contract that simply forwards calls defeats that check. The delay binds an
honest operator and buys time against a stolen key nobody has noticed. It does
not bind an administrator who has decided to abuse the role. The cost of that
abuse is one 48-hour operation, published in full, with the destination address
visible in the log before it lands.

**A halt is bounded in one direction only.** A single halt lasts at most seven
days, so a genuine incident needs a decision inside that window or the market
reopens on its own. A key that re-halts as each window lapses can hold the
market closed until it is rotated out, which takes 48 hours. There is no
permanent kill switch and no way to extend a halt in place.

**Slashing depends on the emergency key.** A slash requires a live freeze, and
only the guardian can freeze. A lost or silent guardian key means no slash can
execute until it is rotated, which takes 48 hours.

**The dispute resolver moves money without delay.** Within one lease it decides
the split between provider, treasury and renter. It is bounded by the metered
runtime and the deposit, and it cannot reach a lease that has finalized, but it
is genuinely an immediate, money-moving role. Custody it accordingly.

**An attestor outage costs the platform and the provider, not the renter.**
If no settlement is signed within 24 hours of access closing, any address can
refund the renter in full. The provider is paid nothing for work it may have
performed. This is the intended direction: the burden of proof sits with the
seller.

**The bond does not cover a renter's loss.** It is a flat 1 USDG per node
against a maximum escrow of 50 USDG per lease. Treat it as an enrollment
deposit that discourages churn and spam, not as collateral.

**A silent gateway can cost the renter the full duration.** If access is never
closed, any address can force it closed at the end of the leased window, which
sets the maximum billable time to the whole duration. The attestor is then free
to sign for all of it.

**The dispute window is five minutes.** A renter who is not watching when a
settlement is proposed cannot contest it, and `finalize` is permissionless the
instant the window closes. Clients must watch for `SettlementProposed`. That
window is the only recourse against an overstated settlement.

**Losing the administrator Safe is unrecoverable.** There is no second path to
routine configuration and no path to resume a halted market. Rotating the
administrator is itself a routine change, so it must be done while the Safe
still works.

**Role distinctness is checked by address, not by control.** Two Safes with the
same signers pass the deployment check. Nothing onchain can tell them apart.

**The deployment script's assertions run in simulation.** They stop a
misconfigured run from being broadcast. They are not a substitute for reading
the deployed state afterwards, from a different machine, against the addresses
in the transaction receipts.

**None of this proves honest execution.** The settlement model proves that
these contracts emitted an event and accepted an attestor-signed proposal. It
does not prove that a supplier ran the workload faithfully, that the hardware
was unmodified, or that offchain metering was correct.
