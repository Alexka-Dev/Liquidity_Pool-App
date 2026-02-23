// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {IV2Router02} from "./interfaces/IV2Router02.sol";
import {IFactory} from "./interfaces/IFactory.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";
import {Pausable} from "openzeppelin-contracts/contracts/utils/Pausable.sol";

contract SwapApp is Ownable, Pausable {
    using SafeERC20 for IERC20;

    /// @notice Router compatible con UniswapV2
    address public immutable v2Router02Address;
    /// @notice Factory compatible con UniswapV2
    address public immutable uniswapFactoryAddress;

    /// @notice Fee in basis points (100 = 1%)
    uint256 public swapFeeBps; // fee on amountIn in swap
    uint256 public liquidityFeeBps; // fee on LP tokens in addLiquidity

    /// @notice Maximum fee allowed (for security reasons)
    uint256 public constant MAX_FEE_BPS = 300; // 3%

    /// @notice Address that receives fees
    address public feeRecipient;

    event SwapTokens(
        address indexed user,
        address indexed tokenIn,
        address indexed tokenOut,
        uint256 amountIn,
        uint256 amountOut,
        uint256 feeTaken
    );

    event AddLiquidity(
        address indexed user,
        address indexed tokenA,
        address indexed tokenB,
        uint256 amountA,
        uint256 amountB,
        uint256 lpToUser,
        uint256 lpToProtocol
    );

    event RemoveLiquidity(
        address indexed user,
        address indexed tokenA,
        address indexed tokenB,
        uint256 lpBurned,
        uint256 amountAOut,
        uint256 amountBOut
    );

    event FeesUpdated(
        uint256 swapFeeBps,
        uint256 liquidityFeeBps,
        address feeRecipient
    );
    event EmergencyTokenRescue(
        address indexed token,
        address indexed to,
        uint256 amount
    );

    constructor(
        address v2Router02Address_,
        address uniswapFactoryAddress_,
        address owner_,
        address feeRecipient_
    ) Ownable(owner_) {
        require(v2Router02Address_ != address(0), "Invalid router");
        require(uniswapFactoryAddress_ != address(0), "Invalid factory");
        require(feeRecipient_ != address(0), "Invalid feeRecipient");

        v2Router02Address = v2Router02Address_;
        uniswapFactoryAddress = uniswapFactoryAddress_;
        feeRecipient = feeRecipient_;
    }

    // --------- Admin / config ---------

    function setFees(
        uint256 _swapFeeBps,
        uint256 _liquidityFeeBps,
        address _feeRecipient
    ) external onlyOwner {
        require(_swapFeeBps <= MAX_FEE_BPS, "swap fee too high");
        require(_liquidityFeeBps <= MAX_FEE_BPS, "liquidity fee too high");
        require(_feeRecipient != address(0), "invalid feeRecipient");

        swapFeeBps = _swapFeeBps;
        liquidityFeeBps = _liquidityFeeBps;
        feeRecipient = _feeRecipient;

        emit FeesUpdated(_swapFeeBps, _liquidityFeeBps, _feeRecipient);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Rescue of stuck tokens (not user LP if you want to be strict)
    function rescueTokens(
        address token,
        address to,
        uint256 amount
    ) external onlyOwner {
        require(to != address(0), "invalid to");
        IERC20(token).safeTransfer(to, amount);
        emit EmergencyTokenRescue(token, to, amount);
    }

    // --------- Universal Swaps ---------

    function swapTokens(
        uint256 amountIn_,
        uint256 amountOutMin_,
        address[] memory path_,
        uint256 deadline_
    ) public whenNotPaused returns (uint256) {
        require(path_.length >= 2, "invalid path");
        address tokenIn = path_[0];
        address tokenOut = path_[path_.length - 1];
        require(
            tokenIn != address(0) && tokenOut != address(0),
            "invalid tokens"
        );

        // Fee charged on amountIn
        uint256 feeAmount = (amountIn_ * swapFeeBps) / 10_000;
        uint256 amountInAfterFee = amountIn_ - feeAmount;

        // Transfer tokens from user to contract
        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn_);
        if (feeAmount > 0) {
            IERC20(tokenIn).safeTransfer(feeRecipient, feeAmount);
        }

        IERC20(tokenIn).approve(v2Router02Address, amountInAfterFee);

        uint[] memory amountOuts = IV2Router02(v2Router02Address)
            .swapExactTokensForTokens(
                amountInAfterFee,
                amountOutMin_,
                path_,
                msg.sender,
                deadline_
            );

        uint256 amountOut = amountOuts[amountOuts.length - 1];

        emit SwapTokens(
            msg.sender,
            tokenIn,
            tokenOut,
            amountInAfterFee,
            amountOut,
            feeAmount
        );

        return amountOut;
    }

    // --------- Universal Add liquidity ---------

    /// @notice Add liquidity to any ERC20 pair (user contributes both tokens)
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        uint256 deadline
    ) public whenNotPaused {
        require(tokenA != address(0) && tokenB != address(0), "invalid tokens");
        require(tokenA != tokenB, "identical tokens");

        // Transfer tokens from user to contract.
        IERC20(tokenA).safeTransferFrom(
            msg.sender,
            address(this),
            amountADesired
        );
        IERC20(tokenB).safeTransferFrom(
            msg.sender,
            address(this),
            amountBDesired
        );

        IERC20(tokenA).approve(v2Router02Address, amountADesired);
        IERC20(tokenB).approve(v2Router02Address, amountBDesired);

        (uint256 amountA, uint256 amountB, uint256 lpTokenAmount) = IV2Router02(
            v2Router02Address
        ).addLiquidity(
                tokenA,
                tokenB,
                amountADesired,
                amountBDesired,
                amountAMin,
                amountBMin,
                address(this),
                deadline
            );

        // Fee in LP tokens (POL)
        uint256 lpFee = (lpTokenAmount * liquidityFeeBps) / 10_000;
        uint256 lpToUser = lpTokenAmount - lpFee;

        // Obtener dirección del LP token
        address lpToken = IFactory(uniswapFactoryAddress).getPair(
            tokenA,
            tokenB
        );
        require(lpToken != address(0), "pair does not exist");

        // Send LP tokens to user
        IERC20(lpToken).safeTransfer(msg.sender, lpToUser);
        // LP of protocol stays in the contract (POL)

        // Devolver sobrantes (si los hay) al usuario
        uint256 remainingA = IERC20(tokenA).balanceOf(address(this));
        uint256 remainingB = IERC20(tokenB).balanceOf(address(this));
        if (remainingA > 0) {
            IERC20(tokenA).safeTransfer(msg.sender, remainingA);
        }
        if (remainingB > 0) {
            IERC20(tokenB).safeTransfer(msg.sender, remainingB);
        }

        emit AddLiquidity(
            msg.sender,
            tokenA,
            tokenB,
            amountA,
            amountB,
            lpToUser,
            lpFee
        );
    }

    // --------- UniversalRemove liquidity ---------

    /// @notice Remove liquidity for any ERC20 pair. User receives both tokens
    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint256 liquidityAmount,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external whenNotPaused {
        require(tokenA != address(0) && tokenB != address(0), "invalid tokens");
        require(to != address(0), "invalid to");

        address lpToken = IFactory(uniswapFactoryAddress).getPair(
            tokenA,
            tokenB
        );
        require(lpToken != address(0), "pair does not exist");

        IERC20(lpToken).safeTransferFrom(
            msg.sender,
            address(this),
            liquidityAmount
        );
        IERC20(lpToken).approve(v2Router02Address, liquidityAmount);

        uint256 balanceABefore = IERC20(tokenA).balanceOf(to);
        uint256 balanceBBefore = IERC20(tokenB).balanceOf(to);

        IV2Router02(v2Router02Address).removeLiquidity(
            tokenA,
            tokenB,
            liquidityAmount,
            amountAMin,
            amountBMin,
            to,
            deadline
        );

        uint256 balanceAAfter = IERC20(tokenA).balanceOf(to);
        uint256 balanceBAfter = IERC20(tokenB).balanceOf(to);

        emit RemoveLiquidity(
            msg.sender,
            tokenA,
            tokenB,
            liquidityAmount,
            balanceAAfter - balanceABefore,
            balanceBAfter - balanceBBefore
        );
    }

    function withdrawFees(address token) external {
        require(
            msg.sender == owner() || msg.sender == feeRecipient,
            "Not authorized"
        );

        uint256 balance = IERC20(token).balanceOf(address(this));
        require(balance > 0, "No fees to withdraw");

        IERC20(token).safeTransfer(feeRecipient, balance);

        // Reutilizamos el evento de rescate
        emit EmergencyTokenRescue(token, feeRecipient, balance);
    }
}
