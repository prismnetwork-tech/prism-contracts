// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.30;

import { IERC20 } from "../src/interfaces/IERC20.sol";
import { AdminTimelockV1 } from "../src/AdminTimelockV1.sol";
import { LeaseEscrowV1 } from "../src/LeaseEscrowV1.sol";
import { NodeRegistryV1 } from "../src/NodeRegistryV1.sol";

contract TimelockUsd is IERC20 {
    mapping(address account => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 approved = allowance[from][msg.sender];
        if (approved != type(uint256).max) allowance[from][msg.sender] = approved - amount;
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) private {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}

contract RefusingTarget {
    error TargetRefused(uint256 code);

    function poke() external pure {
        revert TargetRefused(7);
    }
}

contract AdminTimelockV1Test {
    VmTimelock private constant VM =
        VmTimelock(address(uint160(uint256(keccak256("hevm cheat code")))));
    TimelockUsd private usd;
    NodeRegistryV1 private registry;
    LeaseEscrowV1 private escrow;
    AdminTimelockV1 private timelock;
    bytes32 private constant NODE_ID = keccak256("timelock-device");
    uint256 private constant ATTESTOR_KEY = 0xA11CE;
    uint256 private constant PROVIDER_KEY = 0xBEEF;
    uint256 private constant SUPPLY = 1_000_000_000;
    address private immutable PROVIDER = VM.addr(PROVIDER_KEY);
    address private constant TREASURY = address(0xCAFE);
    address private constant EMERGENCY = address(0xE111);
    address private constant RESOLVER = address(0x9E50);
    address private constant REPLACEMENT = address(0xB0B);
    address private constant OUTSIDER = address(0xD00D);
    address private constant ATTACKER = address(0xBAD);

    function setUp() public {
        usd = new TimelockUsd();
        timelock = new AdminTimelockV1(address(this));
        registry = new NodeRegistryV1(usd, TREASURY, EMERGENCY);
        escrow = new LeaseEscrowV1(
            usd,
            registry,
            address(timelock),
            address(this),
            VM.addr(ATTESTOR_KEY),
            TREASURY,
            EMERGENCY,
            RESOLVER
        );
        registry.setEscrow(address(escrow), true);
        registry.transferOwnership(address(timelock));
        _runThroughTimelock(
            address(escrow), abi.encodeCall(escrow.unpause, ()), keccak256("open the market")
        );

        usd.mint(address(this), SUPPLY);
        usd.mint(PROVIDER, SUPPLY);
        usd.approve(address(escrow), type(uint256).max);
        VM.prank(PROVIDER);
        usd.approve(address(registry), type(uint256).max);
        _registerNode();
    }

    function testScheduleRecordsTheDelayAndAReproducibleId() public {
        bytes memory data = abi.encodeCall(escrow.setGateway, (REPLACEMENT));
        bytes32 salt = keccak256("rotate gateway");
        bytes32 operationId = timelock.schedule(address(escrow), 0, data, salt);

        (uint64 executeAfter, bool executed) = timelock.operations(operationId);
        require(executeAfter == block.timestamp + timelock.MIN_DELAY(), "delay was not applied");
        require(!executed, "scheduling marked the operation executed");
        require(
            operationId == timelock.hashOperation(address(escrow), 0, data, salt),
            "operation id is not reproducible off chain"
        );
        require(escrow.gateway() == address(this), "scheduling changed the target");
    }

    function testExecuteWaitsForTheFullDelay() public {
        bytes memory data = abi.encodeCall(escrow.setGateway, (REPLACEMENT));
        bytes32 salt = keccak256("rotate gateway");
        timelock.schedule(address(escrow), 0, data, salt);

        VM.warp(block.timestamp + 48 hours - 1);
        (bool early,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 0, data, salt)));
        require(!early, "operation executed one second early");

        VM.warp(block.timestamp + 1);
        timelock.execute(address(escrow), 0, data, salt);
        require(escrow.gateway() == REPLACEMENT, "operation did not land on the delay boundary");
    }

    function testOnlyTheAdminCanScheduleOrCancel() public {
        bytes memory data = abi.encodeCall(escrow.setAttestor, (REPLACEMENT));
        bytes32 salt = keccak256("rotate attestor");

        VM.prank(OUTSIDER);
        (bool scheduled,) = address(timelock)
            .call(abi.encodeCall(timelock.schedule, (address(escrow), 0, data, salt)));
        require(!scheduled, "a non-admin scheduled an operation");

        bytes32 operationId = timelock.schedule(address(escrow), 0, data, salt);
        VM.prank(OUTSIDER);
        (bool cancelled,) = address(timelock).call(abi.encodeCall(timelock.cancel, (operationId)));
        require(!cancelled, "a non-admin cancelled a pending operation");
    }

    function testARipeOperationStillNeedsTheAdminToFireIt() public {
        bytes memory data = abi.encodeCall(escrow.setAttestor, (REPLACEMENT));
        bytes32 salt = keccak256("rotate attestor");
        timelock.schedule(address(escrow), 0, data, salt);

        VM.warp(block.timestamp + 48 hours);
        VM.prank(OUTSIDER);
        (bool byOutsider, bytes memory outsiderError) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 0, data, salt)));
        require(
            !byOutsider && bytes4(outsiderError) == AdminTimelockV1.NotAdmin.selector,
            "an unrelated caller fired a ripe operation"
        );

        timelock.execute(address(escrow), 0, data, salt);
        require(escrow.attestor() == REPLACEMENT, "the admin could not execute");
    }

    function testExecutedOperationCannotBeReplayed() public {
        bytes memory data = abi.encodeCall(registry.setTreasury, (REPLACEMENT));
        bytes32 salt = keccak256("rotate treasury");
        timelock.schedule(address(registry), 0, data, salt);

        VM.warp(block.timestamp + 48 hours);
        timelock.execute(address(registry), 0, data, salt);
        (bool replayed,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(registry), 0, data, salt)));
        require(!replayed, "an executed operation ran twice");
    }

    function testCancelledOperationCannotExecute() public {
        bytes memory data = abi.encodeCall(escrow.setGateway, (ATTACKER));
        bytes32 salt = keccak256("cancel me");
        bytes32 operationId = timelock.schedule(address(escrow), 0, data, salt);
        timelock.cancel(operationId);

        VM.warp(block.timestamp + 48 hours);
        (bool executed,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 0, data, salt)));
        require(!executed, "a cancelled operation executed");
        require(escrow.gateway() == address(this), "a cancelled operation changed the target");
    }

    function testCancellationRestartsTheDelay() public {
        bytes memory data = abi.encodeCall(escrow.setGateway, (REPLACEMENT));
        bytes32 salt = keccak256("cancel and reschedule");
        bytes32 operationId = timelock.schedule(address(escrow), 0, data, salt);
        VM.warp(block.timestamp + 47 hours);
        timelock.cancel(operationId);
        timelock.schedule(address(escrow), 0, data, salt);

        VM.warp(block.timestamp + 47 hours);
        (bool early,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 0, data, salt)));
        require(!early, "rescheduling inherited the cancelled notice period");
    }

    function testSaltSeparatesOtherwiseIdenticalOperations() public {
        bytes memory data = abi.encodeCall(registry.setSuspended, (NODE_ID, true));
        bytes32 first = timelock.schedule(address(registry), 0, data, keccak256("first"));
        bytes32 second = timelock.schedule(address(registry), 0, data, keccak256("second"));
        require(first != second, "identical calls collided on one operation id");

        timelock.cancel(first);
        VM.warp(block.timestamp + 48 hours);
        (bool cancelledRan,) = address(timelock)
            .call(
                abi.encodeCall(timelock.execute, (address(registry), 0, data, keccak256("first")))
            );
        require(!cancelledRan, "cancelling one salt did not leave the other alone");
        timelock.execute(address(registry), 0, data, keccak256("second"));
        require(!registry.isSchedulable(NODE_ID), "the surviving operation did not land");
    }

    function testExecuteRevertsWhenTheTargetCallFails() public {
        RefusingTarget target = new RefusingTarget();
        bytes memory data = abi.encodeCall(target.poke, ());
        bytes32 salt = keccak256("refused call");
        bytes32 operationId = timelock.schedule(address(target), 0, data, salt);

        VM.warp(block.timestamp + 48 hours);
        (bool success, bytes memory returnData) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(target), 0, data, salt)));
        require(!success, "a reverting target reported a successful execution");
        // The operator learns that the call failed but never why: CallFailed carries no payload.
        require(returnData.length == 4, "target revert data survived the timelock");
        require(
            bytes4(returnData) == AdminTimelockV1.CallFailed.selector, "unexpected failure reason"
        );
        (, bool executed) = timelock.operations(operationId);
        require(!executed, "a failed call consumed the operation");
    }

    // A CALL to an address with no code succeeds and does nothing, so a mistyped target would
    // otherwise publish an execution that never happened.
    function testCodelessTargetCannotConsumeAnOperation() public {
        address ghost = address(0xBADBAD);
        bytes memory data = abi.encodeCall(registry.setTreasury, (REPLACEMENT));
        bytes32 salt = keccak256("mistyped registry");
        bytes32 operationId = timelock.schedule(ghost, 0, data, salt);

        VM.warp(block.timestamp + 48 hours);
        (bool executed, bytes memory executeError) =
            address(timelock).call(abi.encodeCall(timelock.execute, (ghost, 0, data, salt)));
        require(
            !executed && bytes4(executeError) == AdminTimelockV1.TargetNotContract.selector,
            "an address with no code reported an execution"
        );
        (, bool consumed) = timelock.operations(operationId);
        require(!consumed, "the mistyped operation was consumed");
        require(registry.treasury() == TREASURY, "the treasury moved unexpectedly");
    }

    // value is part of the committed operation hash but the timelock can never hold native funds,
    // so a value-bearing operation is unexecutable and uncorrectable after the fact.
    function testValueBearingOperationCannotExecute() public {
        VM.deal(address(this), 1 ether);
        (bool funded,) = address(timelock).call{ value: 1 }("");
        require(!funded, "the timelock accepted native value");

        bytes memory data = abi.encodeCall(escrow.setGateway, (REPLACEMENT));
        bytes32 salt = keccak256("value bearing");
        timelock.schedule(address(escrow), 1, data, salt);
        VM.warp(block.timestamp + 48 hours);
        (bool executed,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 1, data, salt)));
        require(!executed, "an unfundable operation executed");
    }

    // Executing leaves executeAfter set, so a deterministic salt convention such as
    // keccak256("unpause") is spent the first time it is used and cannot be reused in an incident.
    function testExecutedOperationBurnsItsSalt() public {
        bytes memory data = abi.encodeCall(escrow.unpause, ());
        bytes32 salt = keccak256("open the market");
        VM.prank(EMERGENCY);
        escrow.pause();

        (bool rescheduled,) = address(timelock)
            .call(abi.encodeCall(timelock.schedule, (address(escrow), 0, data, salt)));
        require(!rescheduled, "an executed operation was scheduled again");
        (bool cancelled,) = address(timelock)
            .call(
                abi.encodeCall(
                    timelock.cancel, (timelock.hashOperation(address(escrow), 0, data, salt))
                )
            );
        require(!cancelled, "an executed operation was cancelled");
        require(escrow.paused(), "the escrow resumed on a burnt salt");
    }

    // A ripe operation keeps a bounded window, so the notice a change gives the market cannot be
    // spent months before the change lands.
    function testRipeOperationExpiresAfterTheGracePeriod() public {
        bytes memory gatewayData = abi.encodeCall(escrow.setGateway, (REPLACEMENT));
        bytes memory attestorData = abi.encodeCall(escrow.setAttestor, (REPLACEMENT));
        timelock.schedule(address(escrow), 0, gatewayData, keccak256("gateway"));
        timelock.schedule(address(escrow), 0, attestorData, keccak256("attestor"));

        VM.warp(block.timestamp + 48 hours + timelock.GRACE_PERIOD());
        timelock.execute(address(escrow), 0, gatewayData, keccak256("gateway"));
        require(escrow.gateway() == REPLACEMENT, "the last executable second was rejected");

        VM.warp(block.timestamp + 1);
        (bool stale, bytes memory staleError) = address(timelock)
            .call(
                abi.encodeCall(
                    timelock.execute, (address(escrow), 0, attestorData, keccak256("attestor"))
                )
            );
        require(
            !stale && bytes4(staleError) == AdminTimelockV1.OperationExpired.selector,
            "a stale operation still executed"
        );
        require(escrow.attestor() == VM.addr(ATTESTOR_KEY), "the stale rotation landed");

        timelock.schedule(address(escrow), 0, attestorData, keccak256("attestor"));
        VM.warp(block.timestamp + 47 hours);
        (bool early,) = address(timelock)
            .call(
                abi.encodeCall(
                    timelock.execute, (address(escrow), 0, attestorData, keccak256("attestor"))
                )
            );
        require(!early, "the fresh notice inherited the expired one");
        VM.warp(block.timestamp + 1 hours);
        timelock.execute(address(escrow), 0, attestorData, keccak256("attestor"));
        require(escrow.attestor() == REPLACEMENT, "the rescheduled rotation did not land");
    }

    function testEscrowConfigurationIsOnlyReachableThroughTheTimelock() public {
        (bool directGateway, bytes memory gatewayError) =
            address(escrow).call(abi.encodeCall(escrow.setGateway, (REPLACEMENT)));
        require(
            !directGateway && bytes4(gatewayError) == LeaseEscrowV1.NotAdmin.selector,
            "the admin key rotated the gateway without the delay"
        );
        (bool directAttestor, bytes memory attestorError) =
            address(escrow).call(abi.encodeCall(escrow.setAttestor, (REPLACEMENT)));
        require(
            !directAttestor && bytes4(attestorError) == LeaseEscrowV1.NotAdmin.selector,
            "the admin key rotated the attestor without the delay"
        );

        _runThroughTimelock(
            address(escrow), abi.encodeCall(escrow.setGateway, (REPLACEMENT)), keccak256("gateway")
        );
        _runThroughTimelock(
            address(escrow),
            abi.encodeCall(escrow.setAttestor, (REPLACEMENT)),
            keccak256("attestor")
        );
        _runThroughTimelock(
            address(escrow),
            abi.encodeCall(escrow.setTreasury, (REPLACEMENT)),
            keccak256("treasury")
        );
        _runThroughTimelock(
            address(escrow),
            abi.encodeCall(escrow.setDisputeResolver, (REPLACEMENT)),
            keccak256("resolver")
        );
        require(escrow.gateway() == REPLACEMENT, "gateway rotation did not land");
        require(escrow.attestor() == REPLACEMENT, "attestor rotation did not land");
        require(escrow.treasury() == REPLACEMENT, "treasury rotation did not land");
        require(escrow.disputeResolver() == REPLACEMENT, "resolver rotation did not land");
    }

    function testResumeCostsTheFullDelayAfterAnEmergencyPause() public {
        VM.prank(EMERGENCY);
        escrow.pause();
        (bool direct,) = address(escrow).call(abi.encodeCall(escrow.unpause, ()));
        require(!direct, "the admin key resumed the market without the delay");

        bytes memory data = abi.encodeCall(escrow.unpause, ());
        bytes32 salt = keccak256("resume the market");
        timelock.schedule(address(escrow), 0, data, salt);
        VM.warp(block.timestamp + 47 hours);
        (bool early,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 0, data, salt)));
        require(!early, "the market resumed inside the notice period");
        require(escrow.paused(), "the market resumed inside the notice period");

        VM.warp(block.timestamp + 1 hours);
        timelock.execute(address(escrow), 0, data, salt);
        require(!escrow.paused(), "the market did not resume after the delay");
    }

    function testRegistryConfigurationIsOnlyReachableThroughTheTimelock() public {
        (bool directTreasury, bytes memory treasuryError) =
            address(registry).call(abi.encodeCall(registry.setTreasury, (REPLACEMENT)));
        require(
            !directTreasury && bytes4(treasuryError) == NodeRegistryV1.NotOwner.selector,
            "the admin key moved the treasury without the delay"
        );
        (bool directSuspend, bytes memory suspendError) =
            address(registry).call(abi.encodeCall(registry.setSuspended, (NODE_ID, true)));
        require(
            !directSuspend && bytes4(suspendError) == NodeRegistryV1.NotOwner.selector,
            "the admin key suspended a node without the delay"
        );

        _runThroughTimelock(
            address(registry),
            abi.encodeCall(registry.setTreasury, (REPLACEMENT)),
            keccak256("treasury")
        );
        require(registry.treasury() == REPLACEMENT, "treasury rotation did not land");
        _runThroughTimelock(
            address(registry),
            abi.encodeCall(registry.setSuspended, (NODE_ID, true)),
            keccak256("suspend")
        );
        require(!registry.isSchedulable(NODE_ID), "suspension did not land");
    }

    // Migration is phased: a replacement escrow starts taking leases while the outgoing one keeps
    // the authority it needs to settle the leases it already holds.
    function testRegistryMovesToAReplacementEscrowThroughTheTimelock() public {
        LeaseEscrowV1 replacement = new LeaseEscrowV1(
            usd,
            registry,
            address(timelock),
            address(this),
            VM.addr(ATTESTOR_KEY),
            TREASURY,
            EMERGENCY,
            RESOLVER
        );
        (bool direct, bytes memory directError) =
            address(registry).call(abi.encodeCall(registry.setEscrow, (address(replacement), true)));
        require(
            !direct && bytes4(directError) == NodeRegistryV1.NotOwner.selector,
            "the admin key authorized an escrow without the delay"
        );

        _runThroughTimelock(
            address(registry),
            abi.encodeCall(registry.setEscrow, (address(replacement), true)),
            keccak256("authorize the replacement")
        );
        _runThroughTimelock(
            address(replacement),
            abi.encodeCall(replacement.unpause, ()),
            keccak256("open the replacement")
        );
        require(registry.escrows(address(escrow)), "the outgoing escrow lost its authority");

        usd.approve(address(replacement), type(uint256).max);
        uint256 leaseId = replacement.createLease(NODE_ID, 60, keccak256("migrated lease"));
        require(registry.getNode(NODE_ID).activeLeaseId == leaseId, "the replacement took no lease");
        replacement.cancelUnprovisioned(leaseId, keccak256("cancelled"));

        _runThroughTimelock(
            address(registry),
            abi.encodeCall(registry.setEscrow, (address(escrow), false)),
            keccak256("retire the original")
        );
        require(!registry.escrows(address(escrow)), "the outgoing escrow kept its authority");
    }

    // A node confirmed to be taking deposits and delivering nothing stops selling in the same
    // block, without the guardian being able to take a single unit of its bond.
    function testGuardianStopsANodeSellingWithoutWaitingForTheDelay() public {
        VM.prank(EMERGENCY);
        registry.freezeBond(NODE_ID, keccak256("evidence"));

        require(!registry.isSchedulable(NODE_ID), "a frozen node kept selling");
        (bool created,) = address(escrow)
            .call(abi.encodeCall(escrow.createLease, (NODE_ID, 60, keccak256("frozen node"))));
        require(!created, "a frozen node took a new lease");
        require(usd.balanceOf(TREASURY) == 0, "the guardian moved bond");

        VM.prank(EMERGENCY);
        registry.releaseBond(NODE_ID);
        require(registry.isSchedulable(NODE_ID), "the cleared node did not come back");
        escrow.createLease(NODE_ID, 60, keccak256("after the release"));
    }

    // schedule publishes the full calldata, so a slash is always announced before it lands. The
    // freeze is what keeps the bond there to take.
    function testFrozenBondCannotEscapeAScheduledSlash() public {
        uint128 bond = registry.getNode(NODE_ID).bond;
        VM.prank(EMERGENCY);
        registry.freezeBond(NODE_ID, keccak256("evidence"));

        bytes memory data = abi.encodeCall(registry.slash, (NODE_ID, bond, keccak256("evidence")));
        bytes32 salt = keccak256("slash the node");
        timelock.schedule(address(registry), 0, data, salt);

        VM.startPrank(PROVIDER);
        registry.retire(NODE_ID);
        (bool withdrawn, bytes memory withdrawError) =
            address(registry).call(abi.encodeCall(registry.withdrawBond, (NODE_ID, bond)));
        VM.stopPrank();
        require(
            !withdrawn && bytes4(withdrawError) == NodeRegistryV1.BondFrozen.selector,
            "the operator evacuated a frozen bond"
        );

        VM.warp(block.timestamp + 48 hours);
        timelock.execute(address(registry), 0, data, salt);
        require(usd.balanceOf(TREASURY) == bond, "the treasury did not receive the bond");
        require(registry.getNode(NODE_ID).bond == 0, "the bond survived the slash");
    }

    // Slashing a bond the operator was free to withdraw proves nothing, so it fails closed once
    // the freeze that held the bond in place has lapsed.
    function testSlashFailsOnceTheFreezeLapses() public {
        uint128 bond = registry.getNode(NODE_ID).bond;
        VM.prank(EMERGENCY);
        registry.freezeBond(NODE_ID, keccak256("evidence"));
        bytes memory data = abi.encodeCall(registry.slash, (NODE_ID, bond, keccak256("evidence")));
        bytes32 salt = keccak256("slow slash");
        timelock.schedule(address(registry), 0, data, salt);

        VM.warp(block.timestamp + registry.BOND_FREEZE_WINDOW() + 1);
        (bool slashed,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(registry), 0, data, salt)));
        require(!slashed, "a lapsed freeze still carried a slash");
        require(registry.getNode(NODE_ID).bond == bond, "the bond moved");
        require(usd.balanceOf(TREASURY) == 0, "the treasury received a slashed bond");
    }

    // Ownership can only move to a contract, so a single operation cannot hand the registry to a
    // plain key that would then slash and move the treasury with no notice at all.
    function testRegistryOwnershipCannotMoveToAPlainKey() public {
        bytes memory data = abi.encodeCall(registry.transferOwnership, (ATTACKER));
        bytes32 salt = keccak256("hand over the registry");
        timelock.schedule(address(registry), 0, data, salt);
        VM.warp(block.timestamp + 48 hours);
        (bool handed,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(registry), 0, data, salt)));
        require(!handed, "the registry followed a plain key");
        require(registry.owner() == address(timelock), "registry ownership moved");

        AdminTimelockV1 replacement = new AdminTimelockV1(address(this));
        _runThroughTimelock(
            address(registry),
            abi.encodeCall(registry.transferOwnership, (address(replacement))),
            keccak256("move to a replacement timelock")
        );
        require(registry.owner() == address(replacement), "ownership did not reach the successor");

        bytes memory rotateTreasury = abi.encodeCall(registry.setTreasury, (REPLACEMENT));
        (bool direct,) = address(registry).call(rotateTreasury);
        require(!direct, "the successor let the admin key skip the delay");
        replacement.schedule(address(registry), 0, rotateTreasury, keccak256("treasury"));
        VM.warp(block.timestamp + 48 hours);
        replacement.execute(address(registry), 0, rotateTreasury, keccak256("treasury"));
        require(registry.treasury() == REPLACEMENT, "the successor could not govern the registry");
    }

    // Routine administration can move to a replacement timelock. The escrow refuses an address
    // with no code and does not switch until the successor has accepted the role.
    function testEscrowAdminMovesToAReplacementTimelock() public {
        bytes memory toKey = abi.encodeCall(escrow.setAdmin, (ATTACKER));
        bytes32 keySalt = keccak256("hand the escrow to a key");
        timelock.schedule(address(escrow), 0, toKey, keySalt);
        VM.warp(block.timestamp + 48 hours);
        (bool handed,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 0, toKey, keySalt)));
        require(!handed, "the escrow followed a plain key");

        AdminTimelockV1 replacement = new AdminTimelockV1(address(this));
        _runThroughTimelock(
            address(escrow),
            abi.encodeCall(escrow.setAdmin, (address(replacement))),
            keccak256("hand over the escrow")
        );
        require(escrow.admin() == address(timelock), "the escrow moved before the handover landed");

        bytes memory acceptData = abi.encodeCall(escrow.acceptAdmin, ());
        replacement.schedule(address(escrow), 0, acceptData, keccak256("accept the escrow"));
        VM.warp(block.timestamp + 48 hours);
        replacement.execute(address(escrow), 0, acceptData, keccak256("accept the escrow"));
        require(escrow.admin() == address(replacement), "the successor did not take over");

        bytes memory late = abi.encodeCall(escrow.setGateway, (ATTACKER));
        bytes32 lateSalt = keccak256("late rotation");
        timelock.schedule(address(escrow), 0, late, lateSalt);
        VM.warp(block.timestamp + 48 hours);
        (bool stillAdmin,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 0, late, lateSalt)));
        require(!stillAdmin, "the previous admin kept its powers");
    }

    // The Safe behind the timelock can be replaced. The handover waits out the same delay as
    // everything else and takes effect only once the incoming Safe accepts.
    function testTimelockAdminRotatesThroughItsOwnDelay() public {
        address successor = address(0x5AFE);
        (bool direct,) = address(timelock).call(abi.encodeCall(timelock.transferAdmin, (successor)));
        require(!direct, "the admin key rotated itself without the delay");

        _runThroughTimelock(
            address(timelock),
            abi.encodeCall(timelock.transferAdmin, (successor)),
            keccak256("rotate the safe")
        );
        require(timelock.admin() == address(this), "the rotation landed before it was accepted");
        require(timelock.pendingAdmin() == successor, "the rotation was not recorded");

        VM.prank(successor);
        timelock.acceptAdmin();
        require(timelock.admin() == successor, "the successor did not take over");

        (bool stillScheduling,) = address(timelock)
            .call(
                abi.encodeCall(
                    timelock.schedule,
                    (
                        address(escrow),
                        0,
                        abi.encodeCall(escrow.setGateway, (ATTACKER)),
                        keccak256("after the rotation")
                    )
                )
            );
        require(!stillScheduling, "the previous safe kept scheduling rights");
    }

    function testEmergencyPowersDoNotWaitForTheTimelock() public {
        uint256 leaseId = escrow.createLease(NODE_ID, 60, keccak256("disputed lease"));
        escrow.startAccess(leaseId);
        VM.warp(block.timestamp + 60);
        escrow.closeAccess(leaseId);
        _propose(leaseId, 60, keccak256("receipt"));
        escrow.dispute(leaseId);

        VM.prank(RESOLVER);
        escrow.resolveDispute(leaseId, 60, keccak256("resolved"));
        require(
            escrow.getLease(leaseId).status == LeaseEscrowV1.LeaseStatus.Finalized,
            "dispute resolution waited on the timelock"
        );

        VM.prank(EMERGENCY);
        escrow.pause();
        (bool created,) = address(escrow)
            .call(abi.encodeCall(escrow.createLease, (NODE_ID, 60, keccak256("after the pause"))));
        require(!created, "the escrow kept selling after an emergency pause");
    }

    function testTimelockCannotReachTheEmergencyPowers() public {
        bytes memory pauseData = abi.encodeCall(escrow.pause, ());
        bytes32 salt = keccak256("pause through the timelock");
        timelock.schedule(address(escrow), 0, pauseData, salt);
        VM.warp(block.timestamp + 48 hours);
        (bool scheduledPause,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(escrow), 0, pauseData, salt)));
        require(!scheduledPause, "an emergency pause landed through the timelock");

        uint256 leaseId = escrow.createLease(NODE_ID, 60, keccak256("emergency reach"));
        escrow.startAccess(leaseId);
        VM.warp(block.timestamp + 60);
        escrow.closeAccess(leaseId);
        _propose(leaseId, 60, keccak256("receipt"));
        escrow.dispute(leaseId);

        VM.startPrank(address(timelock));
        (bool paused, bytes memory pauseError) =
            address(escrow).call(abi.encodeCall(escrow.pause, ()));
        (bool resolved, bytes memory resolveError) = address(escrow)
            .call(abi.encodeCall(escrow.resolveDispute, (leaseId, 60, keccak256("resolved"))));
        (bool frozen, bytes memory freezeError) = address(registry)
            .call(abi.encodeCall(registry.freezeBond, (NODE_ID, keccak256("evidence"))));
        VM.stopPrank();

        require(
            !paused && bytes4(pauseError) == LeaseEscrowV1.NotAdmin.selector,
            "the timelocked admin reached the emergency pause"
        );
        require(
            !resolved && bytes4(resolveError) == LeaseEscrowV1.NotAdmin.selector,
            "the timelocked admin reached dispute resolution"
        );
        require(
            !frozen && bytes4(freezeError) == NodeRegistryV1.NotGuardian.selector,
            "the timelocked admin reached the registry guardian"
        );
        require(!escrow.paused(), "the market was paused outside the emergency role");
        require(
            escrow.getLease(leaseId).status == LeaseEscrowV1.LeaseStatus.Disputed,
            "the lease moved outside the emergency role"
        );
    }

    // script/Deploy.s.sol wires the emergency, guardian and dispute roles to addresses outside the
    // Safe that governs the timelock, so no single key holds both halves of the split.
    function testDeployedTopologyKeepsTheEmergencyRolesOutsideTheTimelock() public {
        address safe = address(0x5AFE);
        AdminTimelockV1 deployedTimelock = new AdminTimelockV1(safe);
        NodeRegistryV1 deployedRegistry = new NodeRegistryV1(usd, TREASURY, EMERGENCY);
        LeaseEscrowV1 deployedEscrow = new LeaseEscrowV1(
            usd,
            deployedRegistry,
            address(deployedTimelock),
            address(this),
            VM.addr(ATTESTOR_KEY),
            TREASURY,
            EMERGENCY,
            RESOLVER
        );
        deployedRegistry.setEscrow(address(deployedEscrow), true);
        deployedRegistry.transferOwnership(address(deployedTimelock));

        bytes memory data = abi.encodeCall(deployedEscrow.unpause, ());
        bytes32 salt = keccak256("open the market");
        VM.startPrank(safe);
        deployedTimelock.schedule(address(deployedEscrow), 0, data, salt);
        VM.warp(block.timestamp + 48 hours);
        deployedTimelock.execute(address(deployedEscrow), 0, data, salt);

        (bool direct,) =
            address(deployedEscrow).call(abi.encodeCall(deployedEscrow.setGateway, (safe)));
        (bool halted, bytes memory haltError) =
            address(deployedEscrow).call(abi.encodeCall(deployedEscrow.pause, ()));
        (bool frozen, bytes memory freezeError) = address(deployedRegistry)
            .call(abi.encodeCall(deployedRegistry.freezeBond, (NODE_ID, keccak256("evidence"))));
        VM.stopPrank();

        require(!direct, "routine configuration escaped the delay");
        require(
            !halted && bytes4(haltError) == LeaseEscrowV1.NotAdmin.selector,
            "the timelock safe also held the emergency halt"
        );
        require(
            !frozen && bytes4(freezeError) == NodeRegistryV1.NotGuardian.selector,
            "the timelock safe also held the registry guardian"
        );
        require(!deployedEscrow.paused(), "the market halted");
    }

    function _runThroughTimelock(address target, bytes memory data, bytes32 salt) private {
        timelock.schedule(target, 0, data, salt);
        VM.warp(block.timestamp + 48 hours);
        timelock.execute(target, 0, data, salt);
    }

    function _propose(uint256 leaseId, uint64 usageSeconds, bytes32 receiptHash) private {
        LeaseEscrowV1.Lease memory lease = escrow.getLease(leaseId);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                escrow.domainSeparator(),
                keccak256(
                    abi.encode(
                        escrow.SETTLEMENT_TYPEHASH(),
                        leaseId,
                        usageSeconds,
                        receiptHash,
                        lease.nonce,
                        deadline
                    )
                )
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = VM.sign(ATTESTOR_KEY, digest);
        escrow.proposeSettlement(
            leaseId, usageSeconds, receiptHash, deadline, abi.encodePacked(r, s, v)
        );
    }

    function _registerNode() private {
        bytes32 metadataHash = keccak256("timelock-offer");
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = registry.enrollmentDigest(
            NODE_ID,
            NODE_ID,
            PROVIDER,
            PROVIDER,
            3_000,
            metadataHash,
            registry.enrollmentNonces(PROVIDER),
            deadline
        );
        (uint8 v, bytes32 r, bytes32 s) = VM.sign(PROVIDER_KEY, digest);
        VM.prank(PROVIDER);
        registry.register(
            NODE_ID, NODE_ID, PROVIDER, 3_000, metadataHash, deadline, abi.encodePacked(r, s, v)
        );
    }
}

interface VmTimelock {
    function addr(uint256 privateKey) external returns (address keyAddr);
    function deal(address account, uint256 newBalance) external;
    function sign(uint256 privateKey, bytes32 digest)
        external
        returns (uint8 v, bytes32 r, bytes32 s);
    function warp(uint256 newTimestamp) external;
    function prank(address msgSender) external;
    function startPrank(address msgSender) external;
    function stopPrank() external;
}
