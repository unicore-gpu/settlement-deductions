// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {IERC165} from "forge-std/interfaces/IERC165.sol";
import {ISettlementDeductionPolicy} from "../src/interfaces/ISettlementDeductionPolicy.sol";
import {SettlementDeductionPolicy} from "../src/SettlementDeductionPolicy.sol";
import {ISettlementDeductions, ISettlementCredit, ISettlementVault} from "../src/interfaces/ISettlementDeductions.sol";
import {ExampleEscrow} from "../src/examples/ExampleEscrow.sol";
import {Schedule} from "./SettlementDeductionPolicy.t.sol";

/// A token that logs its transfers and may first call a hook that anyone can set. An
/// ERC-777 token calls before the move only the holder's own hook (`tokensToSend`), which
/// only the holder or its ERC-1820 manager can register; the payee's hook
/// (`tokensReceived`) runs after the move.
contract HookToken {
    event Transfer(address indexed from, address indexed to, uint256 value);
    mapping(address => uint256) public balanceOf;
    address public hook;
    function mint(address a, uint256 v) external { balanceOf[a] += v; }
    function setHook(address h) external { hook = h; }
    function transferFrom(address f, address to, uint256 a) external returns (bool) { return _move(f, to, a); }
    function transfer(address to, uint256 a) external returns (bool) {
        if (hook != address(0)) Creator(hook).onTransfer();
        return _move(msg.sender, to, a);
    }
    function _move(address f, address to, uint256 a) private returns (bool) {
        balanceOf[f] -= a;
        balanceOf[to] += a;
        emit Transfer(f, to, a);
        return true;
    }
}

/// A task creator that pays out several times in one transaction, and can try to start a
/// payout from inside another one's transfer.
contract Creator {
    ExampleEscrow immutable e;
    uint256 public id;
    uint256 nested;
    bool armed;
    bool refunding;
    bytes public refusal;
    constructor(ExampleEscrow e_) { e = e_; }
    function create(address asset, uint256 a, address payee) external { id = e.createTask(asset, a, payee); }
    function payParts(uint256[] calldata parts) external {
        for (uint256 i = 0; i < parts.length; i++) e.payPart(id, parts[i]);
    }
    function payNested(uint256 outer, uint256 inner) external {
        nested = inner;
        armed = true;
        e.payPart(id, outer);
    }
    function payRefundingInside(uint256 outer) external {
        refunding = true;
        armed = true;
        e.payPart(id, outer);
    }
    function onTransfer() external {
        if (!armed) return;
        armed = false;
        if (refunding) {
            try e.refund(id) {} catch (bytes memory why) { refusal = why; }
        } else {
            try e.payPart(id, nested) {} catch (bytes memory why) { refusal = why; }
        }
    }
}

/// A task creator that is also its payee, and pays part then refunds the rest in one call.
contract SelfPayee {
    ExampleEscrow immutable e;
    uint256 public id;
    constructor(ExampleEscrow e_) { e = e_; }
    function create(address asset, uint256 a) external { id = e.createTask(asset, a, address(this)); }
    function assign(SettlementDeductionPolicy p, address r, uint16 bps) external { p.assignPayment(id, r, bps, 0); }
    function payThenRefund(uint256 part) external { e.payPart(id, part); e.refund(id); }
}

/// Section 5, requirements 13 and 14: a reader that knows only this ERC pairs every
/// PayoutSettled for more than nothing with the transfer that paid it, using the task's vault and asset.
contract PairingTest is Test {
    address constant WORKER = address(0xCAFE);
    address constant TREASURY = address(0x7EA5);
    SettlementDeductionPolicy p;
    ExampleEscrow e;
    HookToken token;
    Creator creator;

    function setUp() public {
        Schedule s = new Schedule();
        s.set(TREASURY, 100); // 1%
        address next = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        p = new SettlementDeductionPolicy(next, s, 5000);
        e = new ExampleEscrow(ISettlementDeductions(address(p)));
        token = new HookToken();
        creator = new Creator(e);
        token.mint(address(creator), 1_000);
        creator.create(address(token), 1_000, WORKER);
    }

    /// Pairs each PayoutSettled for more than nothing with the first nonzero transfer of the
    /// task's asset from its vault to the payee, or the PayoutCredited with the same task,
    /// settlement and payee, logged after it and before
    /// the escrow's next PayoutSettled or PayoutWithdrawn. Reads the asset from the policy
    /// after checking through ERC-165 that it claims the profile. Returns how many were paired.
    function _pair(Vm.Log[] memory logs, uint256 id) internal view returns (uint256 paired) {
        address vault = ISettlementVault(address(e)).vaultOf(id);
        address policy = e.deductionPolicy();
        assertTrue(IERC165(policy).supportsInterface(0x01ffc9a7), "supports ERC-165");
        assertFalse(IERC165(policy).supportsInterface(0xffffffff), "not a fallback answering every call");
        assertTrue(IERC165(policy).supportsInterface(type(ISettlementDeductionPolicy).interfaceId), "claims the profile");
        address asset = ISettlementDeductionPolicy(policy).assetOf(id);
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter != address(e) || logs[i].topics[0] != ISettlementCredit.PayoutSettled.selector
                || uint256(logs[i].topics[1]) != id) continue;
            address payee = address(uint160(uint256(logs[i].topics[3])));
            (uint256 amount, uint256 deducted) = abi.decode(logs[i].data, (uint256, uint256));
            uint256 net = amount - deducted;
            if (net == 0) continue; // may have no transfer: nothing to pair
            bool found;
            for (uint256 j = i + 1; j < logs.length && !found; j++) {
                Vm.Log memory l = logs[j];
                if (l.emitter == address(e) && (l.topics[0] == ISettlementCredit.PayoutSettled.selector
                    || l.topics[0] == ISettlementCredit.PayoutWithdrawn.selector)) break;
                if (l.emitter == asset && l.topics[0] == HookToken.Transfer.selector
                    && address(uint160(uint256(l.topics[1]))) == vault
                    && address(uint160(uint256(l.topics[2]))) == payee
                    && abi.decode(l.data, (uint256)) != 0) {
                    assertEq(abi.decode(l.data, (uint256)), net, "transfer = amount - deducted");
                    found = true;
                } else if (l.emitter == address(e) && l.topics[0] == ISettlementCredit.PayoutCredited.selector
                    && l.topics[1] == logs[i].topics[1] && l.topics[2] == logs[i].topics[2]
                    && l.topics[3] == logs[i].topics[3]) {
                    assertEq(abi.decode(l.data, (uint256)), net, "credited = amount - deducted");
                    found = true;
                }
            }
            assertTrue(found, "every payout paired");
            paired++;
        }
    }

    function test_reports_its_vault_and_asset() public view {
        assertTrue(e.supportsInterface(type(ISettlementVault).interfaceId));
        assertEq(type(ISettlementVault).interfaceId, bytes4(0xdaa0bfba));
        assertEq(e.vaultOf(0), address(e));
        assertEq(e.assetOf(0), address(token));
    }

    function test_a_payout_that_nets_nothing_is_not_paired_with_a_refund_after_it() public {
        Schedule s = new Schedule(); // no tax
        address next = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        p = new SettlementDeductionPolicy(next, s, 10_000);
        e = new ExampleEscrow(ISettlementDeductions(address(p)));
        SelfPayee c = new SelfPayee(e);
        token.mint(address(c), 100);
        c.create(address(token), 100);
        c.assign(p, address(0x1E4D), 10_000); // the whole payout to a lender
        vm.recordLogs();
        c.payThenRefund(40); // nets nothing, then 60 back to the same address
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(token.balanceOf(address(c)), 60, "the refund");
        // The trap: after the payout's event, a transfer from the vault to the payee is logged.
        bool settled;
        uint256 trap;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(e) && logs[i].topics[0] == ISettlementCredit.PayoutSettled.selector) settled = true;
            else if (settled && logs[i].emitter == address(token) && logs[i].topics[0] == HookToken.Transfer.selector
                && address(uint160(uint256(logs[i].topics[1]))) == address(e)
                && address(uint160(uint256(logs[i].topics[2]))) == address(c)) trap = abi.decode(logs[i].data, (uint256));
        }
        assertEq(trap, 60, "the refund follows the payout");
        assertEq(_pair(logs, c.id()), 0, "nothing paired with the refund");
    }

    function test_several_payouts_to_one_payee_in_one_transaction_pair() public {
        uint256[] memory parts = new uint256[](3);
        (parts[0], parts[1], parts[2]) = (600, 99, 301); // nets 594, 99, 298
        vm.recordLogs();
        creator.payParts(parts);
        assertEq(_pair(vm.getRecordedLogs(), creator.id()), 3);
        assertEq(token.balanceOf(WORKER), 991);
    }

    /// Without the guard, the inner payout's transfer was logged before the outer one's,
    /// and a reader pairing in order matched each event with the other's transfer.
    function test_a_payout_cannot_start_inside_another() public {
        token.setHook(address(creator));
        vm.recordLogs();
        creator.payNested(600, 300);
        bytes memory refusal = creator.refusal();
        assertEq(refusal, abi.encodeWithSignature("Error(string)", "Escrow: re-entered"));
        assertEq(_pair(vm.getRecordedLogs(), creator.id()), 1);
        assertEq(token.balanceOf(WORKER), 594);
    }

    /// Nor can a refund: it would move funds between the payout's event and its transfer.
    function test_a_refund_cannot_start_inside_a_payout() public {
        token.setHook(address(creator));
        creator.payRefundingInside(600);
        assertEq(creator.refusal(), abi.encodeWithSignature("Error(string)", "Escrow: re-entered"));
        assertEq(token.balanceOf(WORKER), 594);
        assertEq(token.balanceOf(address(creator)), 0, "nothing refunded yet");
    }
}
