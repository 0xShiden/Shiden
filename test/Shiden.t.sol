// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {Test} from "forge-std/Test.sol";
import {Shiden} from "src/Shiden.sol";

uint256 constant SUPPLY = 100_000_000e18;

contract ShidenTest is Test {
    address launch = makeAddr("launch");
    address spender = makeAddr("spender");
    Shiden token = new Shiden(launch);

    function test_DeploysWithFullSupplyAtLaunchAddress() public view {
        assertEq(token.name(), "Shiden");
        assertEq(token.symbol(), "SHIDEN");
        assertEq(token.decimals(), 18);
        assertEq(token.totalSupply(), SUPPLY);
        assertEq(token.balanceOf(launch), SUPPLY);
    }

    function testFuzz_BurnLowersBalanceAndSupplyExactly(uint256 amount) public {
        amount = bound(amount, 0, SUPPLY);

        vm.prank(launch);
        token.burn(amount);

        assertEq(token.balanceOf(launch), SUPPLY - amount);
        assertEq(token.totalSupply(), SUPPLY - amount);
    }

    function testFuzz_BurnAboveBalanceReverts(uint256 amount) public {
        amount = bound(amount, SUPPLY + 1, type(uint256).max);

        vm.expectRevert(
            abi.encodeWithSelector(
                IERC20Errors.ERC20InsufficientBalance.selector, launch, SUPPLY, amount
            )
        );
        vm.prank(launch);
        token.burn(amount);
    }

    function testFuzz_BurnFromSpendsAllowance(uint256 allowance, uint256 amount) public {
        allowance = bound(allowance, 0, SUPPLY);
        amount = bound(amount, 0, allowance);
        vm.prank(launch);
        token.approve(spender, allowance);

        vm.prank(spender);
        token.burnFrom(launch, amount);

        assertEq(token.allowance(launch, spender), allowance - amount);
        assertEq(token.balanceOf(launch), SUPPLY - amount);
        assertEq(token.totalSupply(), SUPPLY - amount);
    }

    function testFuzz_BurnFromAboveAllowanceReverts(uint256 allowance, uint256 amount) public {
        allowance = bound(allowance, 0, SUPPLY - 1);
        amount = bound(amount, allowance + 1, SUPPLY);
        vm.prank(launch);
        token.approve(spender, allowance);

        vm.expectRevert(
            abi.encodeWithSelector(
                IERC20Errors.ERC20InsufficientAllowance.selector, spender, allowance, amount
            )
        );
        vm.prank(spender);
        token.burnFrom(launch, amount);
    }
}

/// @notice Moves and burns tokens between three holders, tracking every token burned.
contract ShidenHandler is Test {
    Shiden public token = new Shiden(address(this));
    address[3] public holders = [address(this), makeAddr("alice"), makeAddr("bob")];
    uint256 public burned;

    function transfer(uint256 from, uint256 to, uint256 amount) external {
        address sender = holders[from % 3];
        amount = bound(amount, 0, token.balanceOf(sender));
        vm.prank(sender);
        assertTrue(token.transfer(holders[to % 3], amount));
    }

    function burn(uint256 from, uint256 amount) external {
        address sender = holders[from % 3];
        // At most a tenth per call, so supply lasts through a full run.
        amount = bound(amount, 0, token.balanceOf(sender) / 10);
        vm.prank(sender);
        token.burn(amount);
        burned += amount;
    }

    function burnFrom(uint256 from, uint256 by, uint256 amount) external {
        address owner = holders[from % 3];
        address spender = holders[by % 3];
        amount = bound(amount, 0, token.balanceOf(owner) / 10);
        vm.prank(owner);
        token.approve(spender, amount);
        vm.prank(spender);
        token.burnFrom(owner, amount);
        burned += amount;
    }
}

contract ShidenInvariantTest is Test {
    ShidenHandler handler = new ShidenHandler();
    Shiden token = handler.token();

    function setUp() public {
        targetContract(address(handler));
        bytes4[] memory actions = new bytes4[](3);
        actions[0] = handler.transfer.selector;
        actions[1] = handler.burn.selector;
        actions[2] = handler.burnFrom.selector;
        targetSelector(FuzzSelector(address(handler), actions));
    }

    function invariant_SupplyFallsOnlyByBurns() public view {
        assertEq(token.totalSupply(), SUPPLY - handler.burned());
    }

    function invariant_BalancesAddUpToSupply() public view {
        uint256 total;
        for (uint256 i; i < 3; i++) {
            total += token.balanceOf(handler.holders(i));
        }
        assertEq(total, token.totalSupply());
    }
}
