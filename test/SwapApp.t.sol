// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {Test} from "forge-std/Test.sol";
import {SwapApp} from "../src/SwapApp.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {IFactory} from "../src/interfaces/IFactory.sol";

contract SwapAppTest is Test {
    SwapApp app;

    // SushiSwap Arbitrum
    address v2Router = 0x1b02dA8Cb0d097eB8D57A175b88c7D8b47997506;
    address factory = 0xc35DADB65012eC5796536bD9864eD8773aBc74C4;

    // Real Tokens
    address usdt = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address dai = 0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1;
    address weth = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;

    /* Note: these addresses are fictitious and are used for testing purposes only.
    You can replace it for real wallets, if you want to prove with your own accounts.*/
    address owner = makeAddr("owner"); // Replace with your address to be the owner of the contract.
    address feeRecipient = makeAddr("feeRecipient"); // Replace with your address to receive fees.
    address user = makeAddr("user"); // Replace with your address to be the user of the contract.

    function setUp() public {
        vm.createSelectFork(vm.envString("ARBITRUM_RPC"));

        app = new SwapApp(v2Router, factory, owner, feeRecipient);

        vm.deal(user, 10 ether);

        // Give real tokens to users.
        deal(usdt, user, 1_000_000 * 1e6);
        deal(dai, user, 1_000_000 * 1e18);
        deal(weth, user, 1_000_000 * 1e18);

        // Give tokens to contract for intern addLiquidity.
        deal(usdt, address(app), 1_000_000 * 1e6);
        deal(dai, address(app), 1_000_000 * 1e18);

        // SetUp fees
        vm.prank(owner);
        app.setFees(100, 100, feeRecipient); // 1% swap, 1% LP
    }

    // ------------------------------------------------------------
    // Constructor & Config
    // ------------------------------------------------------------

    function testDeployment() public view {
        assertEq(app.v2Router02Address(), v2Router);
        assertEq(app.uniswapFactoryAddress(), factory);
        assertEq(app.owner(), owner);
        assertEq(app.feeRecipient(), feeRecipient);
    }

    function testSetFees() public {
        vm.prank(owner);
        app.setFees(50, 75, address(0x1234));

        assertEq(app.swapFeeBps(), 50);
        assertEq(app.liquidityFeeBps(), 75);
        assertEq(app.feeRecipient(), address(0x1234));
    }

    function testSetFeesRevertsIfNotOwner() public {
        vm.expectRevert();
        app.setFees(10, 10, user);
    }

    // ------------------------------------------------------------
    // Pausable
    // ------------------------------------------------------------

    function testPauseAndUnpause() public {
        vm.prank(owner);
        app.pause();
        assertTrue(app.paused());

        vm.prank(owner);
        app.unpause();
        assertFalse(app.paused());
    }

    function testSwapRevertsWhenPaused() public {
        vm.prank(owner);
        app.pause();

        vm.startPrank(user);
        IERC20(usdt).approve(address(app), 1000);

        address[] memory path = new address[](2);
        path[0] = usdt;
        path[1] = dai;

        vm.expectRevert();
        app.swapTokens(1000, 1, path, block.timestamp + 1 hours);
    }

    // ------------------------------------------------------------
    // Rescue tokens
    // ------------------------------------------------------------

    function testRescueTokens() public {
        deal(usdt, address(app), 5000);

        vm.prank(owner);
        app.rescueTokens(usdt, owner, 5000);

        assertEq(IERC20(usdt).balanceOf(owner), 5000);
    }

    // ------------------------------------------------------------
    // Universal Swap
    // ------------------------------------------------------------

    function testSwapTokens() public {
        vm.startPrank(user);

        uint256 amountIn = 10_000 * 1e6;
        IERC20(usdt).approve(address(app), amountIn);

        address[] memory path = new address[](2);
        path[0] = usdt;
        path[1] = dai;

        uint256 daiBefore = IERC20(dai).balanceOf(user);

        app.swapTokens(amountIn, 1, path, block.timestamp + 1 hours);

        uint256 daiAfter = IERC20(dai).balanceOf(user);

        assertGt(daiAfter, daiBefore);
    }

    // ------------------------------------------------------------
    // Fuzz swap
    // ------------------------------------------------------------

    function testFuzz_SwapTokens(uint256 amountIn) public {
        vm.startPrank(user);

        vm.assume(amountIn > 1e6 && amountIn < 100_000 * 1e6);

        IERC20(usdt).approve(address(app), amountIn);

        address[] memory path = new address[](2);
        path[0] = usdt;
        path[1] = dai;

        uint256 before = IERC20(dai).balanceOf(user);

        app.swapTokens(amountIn, 1, path, block.timestamp + 1 hours);

        uint256 afterBal = IERC20(dai).balanceOf(user);

        assertGt(afterBal, before);
    }

    // ------------------------------------------------------------
    // Add liquidity universal
    // ------------------------------------------------------------

    function testAddLiquidity() public {
        vm.startPrank(user);

        uint256 amountA = 1000 * 1e6;
        uint256 amountB = 1000 * 1e18;

        IERC20(usdt).approve(address(app), amountA);
        IERC20(dai).approve(address(app), amountB);

        address lp = IFactory(factory).getPair(usdt, dai);
        uint256 lpBefore = IERC20(lp).balanceOf(user);

        app.addLiquidity(
            usdt,
            dai,
            amountA,
            amountB,
            0,
            0,
            block.timestamp + 1 hours
        );

        uint256 lpAfter = IERC20(lp).balanceOf(user);

        assertGt(lpAfter, lpBefore);
    }

    // ------------------------------------------------------------
    // Remove liquidity universal
    // ------------------------------------------------------------

    function testRemoveLiquidity() public {
        vm.startPrank(user);

        uint256 amountA = 1000 * 1e6;
        uint256 amountB = 1000 * 1e18;

        IERC20(usdt).approve(address(app), amountA);
        IERC20(dai).approve(address(app), amountB);

        address lp = IFactory(factory).getPair(usdt, dai);

        app.addLiquidity(
            usdt,
            dai,
            amountA,
            amountB,
            0,
            0,
            block.timestamp + 1 hours
        );

        uint256 lpBalance = IERC20(lp).balanceOf(user);
        IERC20(lp).approve(address(app), lpBalance);

        uint256 usdtBefore = IERC20(usdt).balanceOf(user);
        uint256 daiBefore = IERC20(dai).balanceOf(user);

        app.removeLiquidity(
            usdt,
            dai,
            lpBalance,
            0,
            0,
            user,
            block.timestamp + 1 hours
        );

        uint256 usdtAfter = IERC20(usdt).balanceOf(user);
        uint256 daiAfter = IERC20(dai).balanceOf(user);

        assertGt(usdtAfter, usdtBefore);
        assertGt(daiAfter, daiBefore);
    }

    // ------------------------------------------------------------
    // Fuzz remove liquidity
    // ------------------------------------------------------------

    function testFuzz_RemoveLiquidity(uint256 percent) public {
        vm.startPrank(user);

        uint256 amountA = 1000 * 1e6;
        uint256 amountB = 1000 * 1e18;

        IERC20(usdt).approve(address(app), amountA);
        IERC20(dai).approve(address(app), amountB);

        address lp = IFactory(factory).getPair(usdt, dai);

        app.addLiquidity(
            usdt,
            dai,
            amountA,
            amountB,
            0,
            0,
            block.timestamp + 1 hours
        );

        uint256 lpBalance = IERC20(lp).balanceOf(user);
        vm.assume(lpBalance > 0);

        vm.assume(percent > 0 && percent <= 100);

        uint256 lpToBurn = (lpBalance * percent) / 100;
        vm.assume(lpToBurn > 0);

        IERC20(lp).approve(address(app), lpToBurn);

        uint256 usdtBefore = IERC20(usdt).balanceOf(user);
        uint256 daiBefore = IERC20(dai).balanceOf(user);

        app.removeLiquidity(
            usdt,
            dai,
            lpToBurn,
            0,
            0,
            user,
            block.timestamp + 1 hours
        );

        uint256 usdtAfter = IERC20(usdt).balanceOf(user);
        uint256 daiAfter = IERC20(dai).balanceOf(user);

        assertGt(usdtAfter, usdtBefore);
        assertGt(daiAfter, daiBefore);
    }

    // ------------------------------------------------------------
    // Withdraw fees
    // ------------------------------------------------------------

    function testWithdrawFees() public {
        // 1. Simular que el contrato ya tiene tokens de comisiones
        // (Por ejemplo, 100 USDT acumulados)
        uint256 feeAmount = 100 * 1e6;
        deal(usdt, address(app), feeAmount);

        uint256 recipientBalanceBefore = IERC20(usdt).balanceOf(feeRecipient);

        // 2. El owner llama a withdrawFees
        vm.prank(owner);
        app.withdrawFees(usdt);

        // 3. Verificar que el feeRecipient recibió los tokens
        uint256 recipientBalanceAfter = IERC20(usdt).balanceOf(feeRecipient);
        assertEq(recipientBalanceAfter, recipientBalanceBefore + feeAmount);
        assertEq(IERC20(usdt).balanceOf(address(app)), 0);
    }

    function testWithdrawFees_LPTokens() public {
        // 1. Simular la adición de liquidez para generar comisiones en LP
        vm.startPrank(user);
        uint256 amountA = 1000 * 1e6;
        uint256 amountB = 1000 * 1e18;
        IERC20(usdt).approve(address(app), amountA);
        IERC20(dai).approve(address(app), amountB);

        app.addLiquidity(
            usdt,
            dai,
            amountA,
            amountB,
            0,
            0,
            block.timestamp + 1 hours
        );
        vm.stopPrank();

        // 2. Identificar el LP token y ver cuánto acumuló el contrato
        address lpToken = IFactory(factory).getPair(usdt, dai);
        uint256 lpFeesInContract = IERC20(lpToken).balanceOf(address(app));
        assertGt(lpFeesInContract, 0, "No se acumularon fees de LP");

        // 3. El feeRecipient intenta retirar sus ganancias directamente
        vm.prank(feeRecipient);
        app.withdrawFees(lpToken);

        // 4. Verificar
        assertEq(IERC20(lpToken).balanceOf(feeRecipient), lpFeesInContract);
        assertEq(IERC20(lpToken).balanceOf(address(app)), 0);
    }
}
