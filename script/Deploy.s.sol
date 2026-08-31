// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.30;

import { IERC20, IERC20Metadata } from "../src/interfaces/IERC20.sol";
import { AdminTimelockV1 } from "../src/AdminTimelockV1.sol";
import { LeaseEscrowV1 } from "../src/LeaseEscrowV1.sol";
import { NodeRegistryV1 } from "../src/NodeRegistryV1.sol";

interface Vm {
    function envAddress(string calldata name) external returns (address value);
    function envUint(string calldata name) external returns (uint256 value);
    function startBroadcast() external;
    function stopBroadcast() external;
}

contract Deploy {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ROBINHOOD_CHAIN_ID = 4663;
    address private constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;

    function run()
        external
        returns (NodeRegistryV1 registry, LeaseEscrowV1 escrow, AdminTimelockV1 timelock)
    {
        // An endpoint pointing at a chain the operator did not intend is the one deployment
        // mistake that cannot be taken back, so the intended chain is stated and checked.
        require(block.chainid == VM.envUint("PRISM_CHAIN_ID"), "unexpected chain id");
        address[6] memory roles = [
            VM.envAddress("PRISM_ADMIN_SAFE"),
            VM.envAddress("PRISM_GATEWAY_SIGNER"),
            VM.envAddress("PRISM_ATTESTOR_ADDRESS"),
            VM.envAddress("PRISM_TREASURY_SAFE"),
            VM.envAddress("PRISM_EMERGENCY_SAFE"),
            VM.envAddress("PRISM_DISPUTE_RESOLVER")
        ];
        _requireDistinct(roles);
        IERC20 usd = _settlementToken();

        (registry, escrow, timelock) = _deploy(usd, roles);
        _requireWiring(registry, escrow, timelock, usd, roles);
    }

    function _deploy(IERC20 usd, address[6] memory roles)
        private
        returns (NodeRegistryV1 registry, LeaseEscrowV1 escrow, AdminTimelockV1 timelock)
    {
        address admin = roles[0];
        address gateway = roles[1];
        address attestor = roles[2];
        address treasury = roles[3];
        address emergency = roles[4];
        address resolver = roles[5];

        VM.startBroadcast();
        timelock = new AdminTimelockV1(admin);
        registry = new NodeRegistryV1(usd, treasury, emergency);
        escrow = new LeaseEscrowV1(
            usd, registry, address(timelock), gateway, attestor, treasury, emergency, resolver
        );
        registry.setEscrow(address(escrow), true);
        registry.transferOwnership(address(timelock));
        VM.stopBroadcast();
    }

    // Robinhood Chain pins the canonical USDG. Any other chain has to name its settlement token,
    // which is then held to the same code and six-decimal checks.
    function _settlementToken() private returns (IERC20) {
        address token =
            block.chainid == ROBINHOOD_CHAIN_ID ? USDG : VM.envAddress("PRISM_SETTLEMENT_TOKEN");
        require(token.code.length != 0, "settlement token code missing");
        require(IERC20Metadata(token).decimals() == 6, "unexpected settlement token decimals");
        return IERC20(token);
    }

    // The delay only means anything while the emergency and dispute roles sit outside the Safe
    // that governs the timelock.
    function _requireDistinct(address[6] memory roles) private view {
        for (uint256 i = 0; i < roles.length; i++) {
            require(roles[i] != address(0), "role address missing");
            for (uint256 j = i + 1; j < roles.length; j++) {
                require(roles[i] != roles[j], "role addresses must differ");
            }
        }
        // A rehearsal may govern the timelock with a single key. Production may not.
        if (block.chainid == ROBINHOOD_CHAIN_ID) {
            require(roles[0].code.length != 0, "admin safe has no code");
        }
    }

    // A half-wired deployment is worse than none, and the run reverts before anything is
    // broadcast, so the topology is asserted here rather than left to the operator to eyeball.
    function _requireWiring(
        NodeRegistryV1 registry,
        LeaseEscrowV1 escrow,
        AdminTimelockV1 timelock,
        IERC20 usd,
        address[6] memory roles
    ) private view {
        require(timelock.admin() == roles[0], "timelock admin is not the safe");
        require(timelock.pendingAdmin() == address(0), "timelock admin transfer left open");
        require(registry.owner() == address(timelock), "registry ownership was not transferred");
        require(registry.escrows(address(escrow)), "escrow is not authorized on the registry");
        require(address(registry.usd()) == address(usd), "registry token mismatch");
        require(registry.treasury() == roles[3], "registry treasury mismatch");
        require(registry.guardian() == roles[4], "registry guardian mismatch");
        require(escrow.admin() == address(timelock), "escrow admin is not the timelock");
        require(escrow.pendingAdmin() == address(0), "escrow admin transfer left open");
        require(address(escrow.usd()) == address(usd), "escrow token mismatch");
        require(address(escrow.nodeRegistry()) == address(registry), "escrow registry mismatch");
        require(escrow.gateway() == roles[1], "escrow gateway mismatch");
        require(escrow.attestor() == roles[2], "escrow attestor mismatch");
        require(escrow.treasury() == roles[3], "escrow treasury mismatch");
        require(escrow.emergencyAdmin() == roles[4], "escrow emergency admin mismatch");
        require(escrow.disputeResolver() == roles[5], "escrow dispute resolver mismatch");
        require(escrow.paused(), "escrow did not launch halted");
    }
}
