// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.30;

import { Deploy } from "../script/Deploy.s.sol";
import { AdminTimelockV1 } from "../src/AdminTimelockV1.sol";
import { LeaseEscrowV1 } from "../src/LeaseEscrowV1.sol";
import { NodeRegistryV1 } from "../src/NodeRegistryV1.sol";

contract SixDecimalToken {
    function decimals() external pure returns (uint8) {
        return 6;
    }
}

contract EightDecimalToken {
    function decimals() external pure returns (uint8) {
        return 8;
    }
}

// The environment is process-wide while Foundry runs test functions in parallel, so the whole
// deployment story is one sequential case rather than several that would race each other.
contract DeployTest {
    VmDeploy private constant VM =
        VmDeploy(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ROBINHOOD_CHAIN_ID = 4663;
    address private constant ROBINHOOD_USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
    address private constant PLAIN_KEY = address(0x5AFE);
    address private constant GATEWAY = address(0x6A7E);
    address private constant ATTESTOR = address(0xA77E);
    address private constant TREASURY = address(0xCAFE);
    address private constant EMERGENCY = address(0xE111);
    address private constant RESOLVER = address(0x9E50);
    Deploy private deployer;
    SixDecimalToken private token;

    function setUp() public {
        deployer = new Deploy();
        token = new SixDecimalToken();
    }

    function testDeploymentScriptEnforcesTheDocumentedTopology() public {
        _baselineEnv();
        VM.setEnv("PRISM_CHAIN_ID", "4663");
        require(
            _refused(_attempt(), "unexpected chain id"),
            "the deployment landed on an unintended chain"
        );

        _baselineEnv();
        VM.setEnv("PRISM_EMERGENCY_SAFE", VM.toString(PLAIN_KEY));
        require(
            _refused(_attempt(), "role addresses must differ"),
            "one key held both halves of the split"
        );

        _baselineEnv();
        VM.setEnv("PRISM_SETTLEMENT_TOKEN", VM.toString(address(new EightDecimalToken())));
        require(
            _refused(_attempt(), "unexpected settlement token decimals"),
            "the escrow was denominated in the wrong token"
        );

        _baselineEnv();
        VM.chainId(ROBINHOOD_CHAIN_ID);
        VM.setEnv("PRISM_CHAIN_ID", "4663");
        VM.etch(ROBINHOOD_USDG, address(token).code);
        require(
            _refused(_attempt(), "admin safe has no code"),
            "a plain key was allowed to govern the timelock"
        );

        address safe = address(new SixDecimalToken());
        VM.setEnv("PRISM_ADMIN_SAFE", VM.toString(safe));
        VM.setEnv("PRISM_SETTLEMENT_TOKEN", VM.toString(address(new EightDecimalToken())));
        (NodeRegistryV1 registry, LeaseEscrowV1 escrow, AdminTimelockV1 timelock) = deployer.run();

        require(address(escrow.usd()) == ROBINHOOD_USDG, "the environment overrode the pinned USDG");
        require(address(registry.usd()) == ROBINHOOD_USDG, "the registry took a different token");
        require(timelock.admin() == safe, "the timelock did not follow the safe");
        require(registry.owner() == address(timelock), "the registry did not follow the timelock");
        require(escrow.admin() == address(timelock), "the escrow did not follow the timelock");
        require(registry.escrows(address(escrow)), "the escrow was left unauthorized");
        require(registry.guardian() == EMERGENCY, "the guardian did not follow the emergency key");
        require(registry.treasury() == TREASURY, "the registry treasury was not wired");
        require(escrow.gateway() == GATEWAY, "the gateway was not wired");
        require(escrow.attestor() == ATTESTOR, "the attestor was not wired");
        require(escrow.treasury() == TREASURY, "the escrow treasury was not wired");
        require(escrow.emergencyAdmin() == EMERGENCY, "the emergency key was not wired");
        require(escrow.disputeResolver() == RESOLVER, "the dispute resolver was not wired");
        require(escrow.paused(), "the escrow opened for business at deployment");

        (bool resumed,) = address(escrow).call(abi.encodeCall(escrow.unpause, ()));
        require(!resumed, "the market opened without the delay");
    }

    function _baselineEnv() private {
        VM.setEnv("PRISM_CHAIN_ID", "31337");
        VM.setEnv("PRISM_ADMIN_SAFE", VM.toString(PLAIN_KEY));
        VM.setEnv("PRISM_GATEWAY_SIGNER", VM.toString(GATEWAY));
        VM.setEnv("PRISM_ATTESTOR_ADDRESS", VM.toString(ATTESTOR));
        VM.setEnv("PRISM_TREASURY_SAFE", VM.toString(TREASURY));
        VM.setEnv("PRISM_EMERGENCY_SAFE", VM.toString(EMERGENCY));
        VM.setEnv("PRISM_DISPUTE_RESOLVER", VM.toString(RESOLVER));
        VM.setEnv("PRISM_SETTLEMENT_TOKEN", VM.toString(address(token)));
    }

    function _attempt() private returns (bytes memory error) {
        bool deployed;
        (deployed, error) = address(deployer).call(abi.encodeCall(Deploy.run, ()));
        require(!deployed, "a rejected configuration deployed");
    }

    function _refused(bytes memory error, string memory reason) private pure returns (bool) {
        return keccak256(error) == keccak256(abi.encodeWithSignature("Error(string)", reason));
    }
}

interface VmDeploy {
    function chainId(uint256 newChainId) external;
    function etch(address target, bytes calldata newRuntimeBytecode) external;
    function setEnv(string calldata name, string calldata value) external;
    function toString(address value) external pure returns (string memory);
}
