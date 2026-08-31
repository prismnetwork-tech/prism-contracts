// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.30;

import { IERC20 } from "../src/interfaces/IERC20.sol";
import { AdminTimelockV1 } from "../src/AdminTimelockV1.sol";
import { NodeRegistryV1 } from "../src/NodeRegistryV1.sol";
import { LeaseEscrowV1 } from "../src/LeaseEscrowV1.sol";

contract MockUsd is IERC20 {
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

contract TimelockTarget {
    uint256 public value;

    function setValue(uint256 value_) external {
        value = value_;
    }
}

contract LeaseEscrowV1Test {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    MockUsd private usd;
    NodeRegistryV1 private registry;
    LeaseEscrowV1 private escrow;
    AdminTimelockV1 private splitTimelock;
    LeaseEscrowV1 private splitEscrow;
    bytes32 private constant NODE_ID = keccak256("device");
    bytes32 private constant SPLIT_NODE_ID = keccak256("split-device");
    uint256 private constant ATTESTOR_KEY = 0xA11CE;
    uint256 private constant PROVIDER_KEY = 0xBEEF;
    address private immutable PROVIDER = VM.addr(PROVIDER_KEY);
    address private constant TREASURY = address(0xCAFE);
    address private constant EMERGENCY = address(0xE111);
    address private constant RESOLVER = address(0x9E50);
    address private constant OUTSIDER = address(0xD00D);

    function setUp() public {
        usd = new MockUsd();
        registry = new NodeRegistryV1(usd, address(this), address(this));
        escrow = new LeaseEscrowV1(
            usd,
            registry,
            address(this),
            address(this),
            VM.addr(ATTESTOR_KEY),
            TREASURY,
            address(this),
            address(this)
        );
        registry.setEscrow(address(escrow), true);
        escrow.unpause();
        usd.mint(address(this), 1_000_000_000);
        usd.mint(PROVIDER, 1_000_000_000);
        usd.approve(address(registry), type(uint256).max);
        usd.approve(address(escrow), type(uint256).max);
        VM.prank(PROVIDER);
        usd.approve(address(registry), type(uint256).max);
        _register(registry, NODE_ID);
    }

    function testRequiredBondIsFlatMinimum() public view {
        require(registry.requiredBond(1_000) == 1_000_000, "flat minimum applies");
        require(
            registry.requiredBond(type(uint128).max) == 1_000_000, "bond does not scale with rate"
        );
    }

    function testEscrowReservesNodeAndStartsOnlyThroughGateway() public {
        uint256 leaseId = _createLease(3_600);
        LeaseEscrowV1.Lease memory lease = escrow.getLease(leaseId);
        require(lease.deposit == 10_800_000, "incorrect escrow");
        require(lease.duration == 3_600, "incorrect duration");
        require(registry.getNode(NODE_ID).activeLeaseId == leaseId, "node was not reserved");
        escrow.startAccess(leaseId);
        require(
            escrow.getLease(leaseId).status == LeaseEscrowV1.LeaseStatus.Active,
            "access did not start"
        );
    }

    function testClientReferenceCannotBeReused() public {
        bytes32 clientReference = keccak256("quote-reference");
        uint256 leaseId = escrow.createLease(NODE_ID, 60, clientReference);
        escrow.cancelUnprovisioned(leaseId, keccak256("cancelled"));
        (bool reused,) =
            address(escrow).call(abi.encodeCall(escrow.createLease, (NODE_ID, 60, clientReference)));
        require(!reused, "client reference was reused");
    }

    function testEscrowStartsPaused() public {
        LeaseEscrowV1 pausedEscrow = new LeaseEscrowV1(
            usd,
            registry,
            address(this),
            address(this),
            VM.addr(ATTESTOR_KEY),
            address(this),
            address(this),
            address(this)
        );
        require(pausedEscrow.paused(), "deployment must start paused");
    }

    function testEmergencyAdminCanPauseImmediately() public {
        escrow.pause();
        (bool success,) = address(escrow)
            .call(abi.encodeCall(escrow.createLease, (NODE_ID, 60, keccak256("paused"))));
        require(!success, "emergency pause did not stop new escrow");
    }

    function testConfigurationTimelockDefersExecution() public {
        AdminTimelockV1 timelock = new AdminTimelockV1(address(this));
        TimelockTarget target = new TimelockTarget();
        bytes memory data = abi.encodeCall(target.setValue, (42));
        bytes32 salt = keccak256("set value");
        timelock.schedule(address(target), 0, data, salt);

        (bool early,) = address(timelock)
            .call(abi.encodeCall(timelock.execute, (address(target), 0, data, salt)));
        require(!early, "timelock executed before delay");
        VM.warp(block.timestamp + 48 hours);
        timelock.execute(address(target), 0, data, salt);
        require(target.value() == 42, "timelock execution failed");
    }

    function testEscrowCapRejectsLargeLease() public {
        (bool success,) = address(escrow)
            .call(abi.encodeCall(escrow.createLease, (NODE_ID, 21_600, keccak256("large"))));
        require(!success, "lease exceeded the cap");
    }

    function testFinalizationConservesEscrowAndPaysTheSplit() public {
        uint256 leaseId = _createLease(3_600);
        VM.warp(block.timestamp + 1);
        escrow.startAccess(leaseId);
        VM.warp(block.timestamp + 600);
        escrow.closeAccess(leaseId);

        bytes32 receiptHash = keccak256("receipt");
        _propose(escrow, leaseId, 600, receiptHash);
        VM.warp(block.timestamp + 24 hours);
        escrow.finalize(leaseId);

        uint256 charge = 1_800_000;
        require(
            usd.balanceOf(PROVIDER) == 1_000_000_000 - registry.requiredBond(3_000) + 1_620_000,
            "provider share is wrong"
        );
        require(usd.balanceOf(TREASURY) == 180_000, "protocol fee is wrong");
        require(usd.balanceOf(address(this)) == 1_000_000_000 - charge, "renter refund is wrong");
        require(escrow.activeLeaseCount() == 0, "lease was not released");
        require(registry.getNode(NODE_ID).activeLeaseId == 0, "node was not released");
    }

    function testDisputedSettlementCannotFinalizeWithoutAdminResolution() public {
        uint256 leaseId = _createLease(60);
        VM.warp(block.timestamp + 1);
        escrow.startAccess(leaseId);
        VM.warp(block.timestamp + 60);
        escrow.closeAccess(leaseId);
        _propose(escrow, leaseId, 60, keccak256("disputed receipt"));
        escrow.dispute(leaseId);
        VM.warp(block.timestamp + 24 hours);
        (bool finalized,) = address(escrow).call(abi.encodeCall(escrow.finalize, (leaseId)));
        require(!finalized, "disputed settlement finalized");
    }

    function testNodeRegistrationRejectsAnInvalidDeviceBinding() public {
        bytes32 nodeId = keccak256("another-device");
        bytes32 metadataHash = keccak256("another-offer");
        uint256 deadline = block.timestamp + 1 hours;
        VM.prank(PROVIDER);
        (bool registered,) = address(registry)
            .call(
                abi.encodeCall(
                    registry.register,
                    (nodeId, nodeId, PROVIDER, 1_000, metadataHash, deadline, bytes(""))
                )
            );
        require(!registered, "registration accepted an invalid device binding");
    }

    function testNodeRegistrationAcceptsExtremeRateUnderFlatBond() public {
        bytes32 nodeId = keccak256("unbounded-rate-device");
        bytes32 metadataHash = keccak256("unbounded-rate-offer");
        uint128 rate = type(uint128).max;
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = registry.enrollmentDigest(
            nodeId,
            nodeId,
            PROVIDER,
            PROVIDER,
            rate,
            metadataHash,
            registry.enrollmentNonces(PROVIDER),
            deadline
        );
        (uint8 v, bytes32 r, bytes32 s) = VM.sign(PROVIDER_KEY, digest);
        VM.prank(PROVIDER);
        (bool registered,) = address(registry)
            .call(
                abi.encodeCall(
                    registry.register,
                    (
                        nodeId,
                        nodeId,
                        PROVIDER,
                        rate,
                        metadataHash,
                        deadline,
                        abi.encodePacked(r, s, v)
                    )
                )
            );
        require(registered, "flat bond should accept any rate");
        require(registry.getNode(nodeId).bond == 1_000_000, "bond should equal flat minimum");
    }

    function testRetiredNodeCanWithdrawItsEntireBond() public {
        uint128 bonded = registry.getNode(NODE_ID).bond;
        uint256 before = usd.balanceOf(PROVIDER);

        VM.startPrank(PROVIDER);
        registry.retire(NODE_ID);
        registry.withdrawBond(NODE_ID, uint128(bonded));
        VM.stopPrank();

        require(registry.getNode(NODE_ID).bond == 0, "retired bond remained locked");
        require(usd.balanceOf(PROVIDER) == before + bonded, "retired bond was not returned");
    }

    function testActiveNodeCannotWithdrawBelowRequiredBond() public {
        VM.prank(PROVIDER);
        (bool withdrawn,) =
            address(registry).call(abi.encodeCall(registry.withdrawBond, (NODE_ID, uint128(1))));
        require(!withdrawn, "active node withdrew required collateral");
    }

    function testGatewayCannotExtendObservedRuntimeByClosingTwice() public {
        uint256 leaseId = _createLease(600);
        VM.warp(block.timestamp + 1);
        escrow.startAccess(leaseId);
        VM.warp(block.timestamp + 60);
        escrow.closeAccess(leaseId);
        VM.warp(block.timestamp + 60);

        (bool closed,) = address(escrow).call(abi.encodeCall(escrow.closeAccess, (leaseId)));
        require(!closed, "gateway changed an already closed access window");
    }

    function testFuzzSettlementConservesDeposit(uint32 rawDuration, uint32 rawUsage) public {
        uint32 duration = uint32(1 + uint256(rawDuration) % 3_600);
        uint64 usage = uint64(uint256(rawUsage) % (uint256(duration) + 1));
        uint256 renterBefore = usd.balanceOf(address(this));
        uint256 providerBefore = usd.balanceOf(PROVIDER);
        uint256 treasuryBefore = usd.balanceOf(TREASURY);
        uint256 leaseId = _createLease(duration);

        VM.warp(block.timestamp + 1);
        escrow.startAccess(leaseId);
        VM.warp(block.timestamp + usage);
        escrow.closeAccess(leaseId);
        _propose(escrow, leaseId, usage, keccak256(abi.encode(duration, usage)));
        VM.warp(block.timestamp + 24 hours);
        escrow.finalize(leaseId);

        uint256 charged = uint256(usage) * 3_000;
        uint256 fee = charged * escrow.PLATFORM_FEE_BPS() / escrow.BPS_DENOMINATOR();
        require(usd.balanceOf(address(this)) == renterBefore - charged, "renter total changed");
        require(usd.balanceOf(PROVIDER) == providerBefore + charged - fee, "provider total changed");
        require(usd.balanceOf(TREASURY) == treasuryBefore + fee, "treasury total changed");
        require(usd.balanceOf(address(escrow)) == 0, "escrow retained a terminal balance");
    }

    function testEmergencyRoleCannotTouchRoutineConfiguration() public {
        _deploySplitEscrow();

        VM.startPrank(EMERGENCY);
        (bool gatewayRotated,) =
            address(splitEscrow).call(abi.encodeCall(splitEscrow.setGateway, (EMERGENCY)));
        (bool attestorRotated,) =
            address(splitEscrow).call(abi.encodeCall(splitEscrow.setAttestor, (EMERGENCY)));
        splitEscrow.pause();
        (bool resumed,) = address(splitEscrow).call(abi.encodeCall(splitEscrow.unpause, ()));
        VM.stopPrank();

        require(!gatewayRotated, "the emergency role rotated the gateway");
        require(!attestorRotated, "the emergency role rotated the attestor");
        // Resuming is deliberately its own case: it restores service and takes
        // nothing from anyone, so it does not wait out the delay the setters do.
        require(resumed, "the emergency role could not resume the market");
        require(!splitEscrow.paused(), "the market did not resume");
    }

    function testOnlyTheDisputeResolverCanSettleADispute() public {
        _deploySplitEscrow();
        uint256 leaseId = splitEscrow.createLease(SPLIT_NODE_ID, 600, keccak256("split dispute"));
        splitEscrow.startAccess(leaseId);
        VM.warp(block.timestamp + 600);
        splitEscrow.closeAccess(leaseId);
        _propose(splitEscrow, leaseId, 600, keccak256("contested receipt"));
        splitEscrow.dispute(leaseId);
        bytes memory resolveData =
            abi.encodeCall(splitEscrow.resolveDispute, (leaseId, 600, keccak256("resolved")));

        VM.prank(address(splitTimelock));
        (bool byAdmin,) = address(splitEscrow).call(resolveData);
        require(!byAdmin, "the timelocked admin resolved a dispute");
        VM.prank(EMERGENCY);
        (bool byEmergency,) = address(splitEscrow).call(resolveData);
        require(!byEmergency, "the emergency role resolved a dispute");

        VM.prank(RESOLVER);
        splitEscrow.resolveDispute(leaseId, 600, keccak256("resolved"));
        require(
            splitEscrow.getLease(leaseId).status == LeaseEscrowV1.LeaseStatus.Finalized,
            "the dispute resolver could not settle"
        );
        require(usd.balanceOf(TREASURY) == 180_000, "the resolved settlement skipped the fee");
    }

    // The emergency role stops the market taking new leases and reaches nothing else: money
    // already earned under an attestor-signed settlement still moves.
    function testEmergencyRoleCannotVoidAnAttestedSettlement() public {
        _deploySplitEscrow();
        uint256 renterBefore = usd.balanceOf(address(this));
        uint256 providerBefore = usd.balanceOf(PROVIDER);
        uint256 leaseId = splitEscrow.createLease(SPLIT_NODE_ID, 3_600, keccak256("split quote"));
        splitEscrow.startAccess(leaseId);
        VM.warp(block.timestamp + 3_600);
        splitEscrow.closeAccess(leaseId);
        _propose(splitEscrow, leaseId, 3_600, keccak256("delivered"));

        VM.prank(EMERGENCY);
        splitEscrow.pause();
        VM.warp(block.timestamp + splitEscrow.DISPUTE_WINDOW() + 1);
        splitEscrow.finalize(leaseId);

        require(usd.balanceOf(PROVIDER) == providerBefore + 9_720_000, "the provider was not paid");
        require(usd.balanceOf(TREASURY) == 1_080_000, "the protocol fee was skipped");
        require(
            usd.balanceOf(address(this)) == renterBefore - 10_800_000, "the renter was refunded"
        );
    }

    // A halt is an incident window, not a veto: it lapses on its own and the timelock can take
    // the key away for good.
    function testEmergencyPauseExpiresAndTheKeyCanBeRotated() public {
        _deploySplitEscrow();
        VM.prank(EMERGENCY);
        splitEscrow.pause();
        (bool created,) = address(splitEscrow)
            .call(
                abi.encodeCall(splitEscrow.createLease, (SPLIT_NODE_ID, 60, keccak256("blocked")))
            );
        require(!created, "the escrow accepted a lease while paused");

        VM.warp(block.timestamp + splitEscrow.MAX_PAUSE());
        require(!splitEscrow.paused(), "the halt outlived its window");
        splitEscrow.createLease(SPLIT_NODE_ID, 60, keccak256("after the window"));

        _throughTimelock(
            address(splitEscrow),
            abi.encodeCall(splitEscrow.setEmergencyAdmin, (RESOLVER)),
            keccak256("rotate the emergency key")
        );
        VM.prank(EMERGENCY);
        (bool halted,) = address(splitEscrow).call(abi.encodeCall(splitEscrow.pause, ()));
        require(!halted, "the rotated key still halted the market");
    }

    // Gateway silent, attestor silent: the deposit and the node come back without a key.
    function testSilentPlatformReleasesTheDepositAndTheNode() public {
        uint256 renterBefore = usd.balanceOf(address(this));
        uint256 leaseId = _createLease(600);
        escrow.startAccess(leaseId);

        VM.warp(block.timestamp + 601);
        VM.prank(OUTSIDER);
        escrow.forceClose(leaseId);
        require(escrow.getLease(leaseId).accessEndedAt != 0, "the access window stayed open");

        VM.warp(block.timestamp + escrow.SETTLEMENT_TIMEOUT() + 1);
        VM.prank(OUTSIDER);
        escrow.expireSettlement(leaseId, keccak256("no receipt"));

        require(
            escrow.getLease(leaseId).status == LeaseEscrowV1.LeaseStatus.Refunded,
            "the lease never reached a terminal state"
        );
        require(usd.balanceOf(address(this)) == renterBefore, "the deposit was not returned");
        require(registry.getNode(NODE_ID).activeLeaseId == 0, "the node stayed reserved");

        uint128 bonded = registry.getNode(NODE_ID).bond;
        VM.startPrank(PROVIDER);
        registry.retire(NODE_ID);
        registry.withdrawBond(NODE_ID, bonded);
        VM.stopPrank();
        require(registry.getNode(NODE_ID).bond == 0, "the provider could not recover its bond");
    }

    // A resolver that never answers cannot strand the deposit; the contested proposal stands.
    function testUnresolvedDisputeSettlesOnTheSignedProposal() public {
        _deploySplitEscrow();
        uint256 providerBefore = usd.balanceOf(PROVIDER);
        uint256 leaseId = splitEscrow.createLease(SPLIT_NODE_ID, 600, keccak256("split dispute"));
        splitEscrow.startAccess(leaseId);
        VM.warp(block.timestamp + 600);
        splitEscrow.closeAccess(leaseId);
        _propose(splitEscrow, leaseId, 600, keccak256("contested receipt"));
        splitEscrow.dispute(leaseId);

        (bool early,) =
            address(splitEscrow).call(abi.encodeCall(splitEscrow.expireDispute, (leaseId)));
        require(!early, "an open dispute settled inside the resolution window");

        VM.warp(block.timestamp + splitEscrow.DISPUTE_TIMEOUT() + 1);
        VM.prank(OUTSIDER);
        splitEscrow.expireDispute(leaseId);

        require(
            splitEscrow.getLease(leaseId).status == LeaseEscrowV1.LeaseStatus.Finalized,
            "the dispute never settled"
        );
        require(usd.balanceOf(PROVIDER) == providerBefore + 1_620_000, "the provider was not paid");
        require(usd.balanceOf(TREASURY) == 180_000, "the protocol fee was skipped");
    }

    function _propose(
        LeaseEscrowV1 target,
        uint256 leaseId,
        uint64 usageSeconds,
        bytes32 receiptHash
    ) private {
        LeaseEscrowV1.Lease memory lease = target.getLease(leaseId);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                target.domainSeparator(),
                keccak256(
                    abi.encode(
                        target.SETTLEMENT_TYPEHASH(),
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
        target.proposeSettlement(
            leaseId, usageSeconds, receiptHash, deadline, abi.encodePacked(r, s, v)
        );
    }

    function _createLease(uint32 duration) private returns (uint256) {
        return escrow.createLease(
            NODE_ID, duration, keccak256(abi.encode("quote", escrow.leaseCount() + 1))
        );
    }

    function _register(NodeRegistryV1 target, bytes32 nodeId) private {
        bytes32 metadataHash = keccak256("offer");
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = target.enrollmentDigest(
            nodeId,
            nodeId,
            PROVIDER,
            PROVIDER,
            3_000,
            metadataHash,
            target.enrollmentNonces(PROVIDER),
            deadline
        );
        (uint8 v, bytes32 r, bytes32 s) = VM.sign(PROVIDER_KEY, digest);
        VM.prank(PROVIDER);
        target.register(
            nodeId, nodeId, PROVIDER, 3_000, metadataHash, deadline, abi.encodePacked(r, s, v)
        );
    }

    // The deployment script keeps routine administration behind the timelock and hands the
    // emergency levers to a different address; only a split topology can exercise that boundary.
    function _deploySplitEscrow() private {
        NodeRegistryV1 splitRegistry = new NodeRegistryV1(usd, TREASURY, EMERGENCY);
        splitTimelock = new AdminTimelockV1(address(this));
        splitEscrow = new LeaseEscrowV1(
            usd,
            splitRegistry,
            address(splitTimelock),
            address(this),
            VM.addr(ATTESTOR_KEY),
            TREASURY,
            EMERGENCY,
            RESOLVER
        );
        splitRegistry.setEscrow(address(splitEscrow), true);
        splitRegistry.transferOwnership(address(splitTimelock));
        _resume(splitEscrow, keccak256("open the market"));

        usd.approve(address(splitEscrow), type(uint256).max);
        VM.prank(PROVIDER);
        usd.approve(address(splitRegistry), type(uint256).max);
        _register(splitRegistry, SPLIT_NODE_ID);
    }

    function _resume(LeaseEscrowV1 target, bytes32 salt) private {
        _throughTimelock(address(target), abi.encodeCall(target.unpause, ()), salt);
    }

    function _throughTimelock(address target, bytes memory data, bytes32 salt) private {
        splitTimelock.schedule(target, 0, data, salt);
        VM.warp(block.timestamp + splitTimelock.MIN_DELAY());
        splitTimelock.execute(target, 0, data, salt);
    }

    // A pause raised in error must not cost a full timelock delay of downtime.
    function testTimelockCanAlsoStillResume() public {
        _deploySplitEscrow();

        VM.prank(EMERGENCY);
        splitEscrow.pause();
        require(splitEscrow.paused(), "pause did not take");

        VM.prank(address(splitTimelock));
        splitEscrow.unpause();
        require(!splitEscrow.paused(), "the timelock could not resume the market");
    }

    function testStrangerStillCannotResume() public {
        _deploySplitEscrow();

        VM.prank(EMERGENCY);
        splitEscrow.pause();

        VM.prank(address(0xBEEF));
        (bool ok,) = address(splitEscrow).call(abi.encodeCall(splitEscrow.unpause, ()));
        require(!ok, "a stranger resumed the market");
        require(splitEscrow.paused(), "the market resumed for a stranger");
    }

    // The renter owns the whole dispute window. Sharing its final second with
    // finalize turned a last-second dispute into an ordering race.
    function testDisputeWinsTheFinalSecondOfTheWindow() public {
        uint256 leaseId = _createLease(60);
        VM.warp(block.timestamp + 1);
        escrow.startAccess(leaseId);
        VM.warp(block.timestamp + 60);
        escrow.closeAccess(leaseId);
        _propose(escrow, leaseId, 60, keccak256("receipt"));

        VM.warp(escrow.getLease(leaseId).proposedAt + escrow.DISPUTE_WINDOW());
        (bool finalizedEarly,) =
            address(escrow).call(abi.encodeCall(escrow.finalize, (leaseId)));
        require(!finalizedEarly, "finalize landed on the last second of the window");

        escrow.dispute(leaseId);
        require(
            escrow.getLease(leaseId).status == LeaseEscrowV1.LeaseStatus.Disputed,
            "the renter lost the last second of its own window"
        );
    }


    function _registerNode() private {
        bytes32 metadataHash = keccak256("offer");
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

interface Vm {
    function addr(uint256 privateKey) external returns (address keyAddr);
    function sign(uint256 privateKey, bytes32 digest)
        external
        returns (uint8 v, bytes32 r, bytes32 s);
    function warp(uint256 newTimestamp) external;
    function prank(address msgSender) external;
    function startPrank(address msgSender) external;
    function stopPrank() external;
}
