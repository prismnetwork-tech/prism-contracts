// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.30;

contract AdminTimelockV1 {
    uint64 public constant MIN_DELAY = 48 hours;
    uint64 public constant GRACE_PERIOD = 14 days;

    struct Operation {
        uint64 executeAfter;
        bool executed;
    }

    error AlreadyScheduled();
    error CallFailed();
    error InvalidAddress();
    error NotAdmin();
    error NotReady();
    error AlreadyExecuted();
    error OperationExpired();
    error TargetNotContract();
    error UnknownOperation();

    event OperationScheduled(
        bytes32 indexed operationId,
        address indexed target,
        uint256 value,
        bytes data,
        uint64 executeAfter
    );
    event OperationExecuted(bytes32 indexed operationId, address indexed target);
    event OperationCancelled(bytes32 indexed operationId);
    event AdminTransferStarted(address indexed currentAdmin, address indexed pendingAdmin);
    event AdminTransferred(address indexed previousAdmin, address indexed newAdmin);

    address public admin;
    address public pendingAdmin;
    mapping(bytes32 operationId => Operation operation) public operations;

    constructor(address admin_) {
        if (admin_ == address(0)) revert InvalidAddress();
        admin = admin_;
    }

    function schedule(address target, uint256 value, bytes calldata data, bytes32 salt)
        external
        onlyAdmin
        returns (bytes32 operationId)
    {
        if (target == address(0)) revert InvalidAddress();
        operationId = hashOperation(target, value, data, salt);
        Operation memory existing = operations[operationId];
        if (existing.executed) revert AlreadyExecuted();
        // An unexecuted operation that outlived its grace period may be scheduled again, which
        // restarts the notice period rather than reviving a stale one.
        if (existing.executeAfter != 0 && block.timestamp <= _expiry(existing.executeAfter)) {
            revert AlreadyScheduled();
        }
        uint64 executeAfter = uint64(block.timestamp) + MIN_DELAY;
        operations[operationId] = Operation({ executeAfter: executeAfter, executed: false });
        emit OperationScheduled(operationId, target, value, data, executeAfter);
    }

    function cancel(bytes32 operationId) external onlyAdmin {
        Operation memory operation = operations[operationId];
        if (operation.executeAfter == 0) revert UnknownOperation();
        if (operation.executed) revert AlreadyExecuted();
        delete operations[operationId];
        emit OperationCancelled(operationId);
    }

    function execute(address target, uint256 value, bytes calldata data, bytes32 salt)
        external
        onlyAdmin
        returns (bytes memory result)
    {
        bytes32 operationId = hashOperation(target, value, data, salt);
        Operation storage operation = operations[operationId];
        if (operation.executeAfter == 0) revert UnknownOperation();
        if (operation.executed) revert AlreadyExecuted();
        if (block.timestamp < operation.executeAfter) revert NotReady();
        if (block.timestamp > _expiry(operation.executeAfter)) revert OperationExpired();
        // A call to an address with no code succeeds and does nothing, which would consume the
        // operation and publish an execution that never happened.
        if (target.code.length == 0) revert TargetNotContract();
        operation.executed = true;
        (bool success, bytes memory returnData) = target.call{ value: value }(data);
        if (!success) revert CallFailed();
        emit OperationExecuted(operationId, target);
        return returnData;
    }

    function transferAdmin(address admin_) external {
        if (msg.sender != address(this)) revert NotAdmin();
        if (admin_ == address(0)) revert InvalidAddress();
        pendingAdmin = admin_;
        emit AdminTransferStarted(admin, admin_);
    }

    function acceptAdmin() external {
        if (msg.sender != pendingAdmin) revert NotAdmin();
        emit AdminTransferred(admin, msg.sender);
        admin = msg.sender;
        pendingAdmin = address(0);
    }

    function hashOperation(address target, uint256 value, bytes calldata data, bytes32 salt)
        public
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(target, value, data, salt));
    }

    function _expiry(uint64 executeAfter) private pure returns (uint256) {
        return uint256(executeAfter) + GRACE_PERIOD;
    }

    modifier onlyAdmin() {
        if (msg.sender != admin) revert NotAdmin();
        _;
    }
}
