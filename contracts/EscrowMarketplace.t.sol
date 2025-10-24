// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import { EscrowMarketplace } from "./EscrowMarketplace.sol";
import { ISignatureTransfer } from "../lib/permit2/src/interfaces/ISignatureTransfer.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

// Mock ERC20 Token
contract MockERC20 is IERC20 {
    string public name = "Mock Token";
    string public symbol = "MOCK";
    uint8 public decimals = 18;
    
    uint256 private _totalSupply;
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;
    
    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
        _totalSupply += amount;
        emit Transfer(address(0), to, amount);
    }
    
    function totalSupply() external view override returns (uint256) {
        return _totalSupply;
    }
    
    function balanceOf(address account) external view override returns (uint256) {
        return _balances[account];
    }
    
    function transfer(address to, uint256 amount) external override returns (bool) {
        require(_balances[msg.sender] >= amount, "Insufficient balance");
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }
    
    function allowance(address owner, address spender) external view override returns (uint256) {
        return _allowances[owner][spender];
    }
    
    function approve(address spender, uint256 amount) external override returns (bool) {
        _allowances[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }
    
    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        require(_balances[from] >= amount, "Insufficient balance");
        require(_allowances[from][msg.sender] >= amount, "Insufficient allowance");
        _balances[from] -= amount;
        _balances[to] += amount;
        _allowances[from][msg.sender] -= amount;
        emit Transfer(from, to, amount);
        return true;
    }
}

// Mock Permit2
contract MockPermit2 is ISignatureTransfer {
    function permitTransferFrom(
        PermitTransferFrom memory permit,
        SignatureTransferDetails calldata transferDetails,
        address owner,
        bytes calldata /* signature */
    ) external override {
        // Transfer tokens from owner to destination
        MockERC20(permit.permitted.token).transferFrom(
            owner,
            transferDetails.to,
            transferDetails.requestedAmount
        );
    }
    
    function permitWitnessTransferFrom(
        PermitTransferFrom memory,
        SignatureTransferDetails calldata,
        address,
        bytes32,
        string calldata,
        bytes calldata
    ) external pure override {
        revert("Not implemented");
    }
    
    function permitTransferFrom(
        PermitBatchTransferFrom memory,
        SignatureTransferDetails[] calldata,
        address,
        bytes calldata
    ) external pure override {
        revert("Not implemented");
    }
    
    function permitWitnessTransferFrom(
        PermitBatchTransferFrom memory,
        SignatureTransferDetails[] calldata,
        address,
        bytes32,
        string calldata,
        bytes calldata
    ) external pure override {
        revert("Not implemented");
    }
    
    function DOMAIN_SEPARATOR() external pure override returns (bytes32) {
        return bytes32(0);
    }
    
    function invalidateUnorderedNonces(uint256, uint256) external pure override {
        revert("Not implemented");
    }
    
    function nonceBitmap(address, uint256) external pure override returns (uint256) {
        return 0;
    }
}

contract EscrowMarketplaceTest is Test {
    EscrowMarketplace public marketplace;
    MockERC20 public token;
    MockPermit2 public permit2;
    
    address public owner = address(1);
    address public buyer = address(2);
    address public seller = address(3);
    
    uint256 constant INITIAL_BALANCE = 1000 ether;
    uint256 constant ORDER_AMOUNT = 100 ether;

  function setUp() public {
        // Deploy mock contracts
        token = new MockERC20();
        permit2 = new MockPermit2();
        
        // Deploy marketplace
        marketplace = new EscrowMarketplace(address(permit2), owner);
        
        // Mint tokens to buyer
        token.mint(buyer, INITIAL_BALANCE);
        
        // Approve permit2 to spend buyer's tokens
        vm.prank(buyer);
        token.approve(address(permit2), type(uint256).max);
    }
    
    // Helper function to create permit data
    function _createPermit(uint256 amount, uint256 nonce, uint256 deadline) 
        internal 
        view 
        returns (ISignatureTransfer.PermitTransferFrom memory) 
    {
        return ISignatureTransfer.PermitTransferFrom({
            permitted: ISignatureTransfer.TokenPermissions({
                token: address(token),
                amount: amount
            }),
            nonce: nonce,
            deadline: deadline
        });
    }
    
    // ============ Constructor Tests ============
    
    function test_Constructor() public view {
        assertEq(address(marketplace.permit2()), address(permit2));
        assertEq(marketplace.owner(), owner);
        assertEq(marketplace.platformFee(), 250); // 2.5%
        assertEq(marketplace.nextOrderId(), 0);
    }
    
    function test_ConstructorRevertsOnZeroPermit2() public {
        vm.expectRevert("Invalid Permit2 address");
        new EscrowMarketplace(address(0), owner);
    }
    
    function test_ConstructorRevertsOnZeroOwner() public {
        vm.expectRevert(); // OpenZeppelin Ownable throws OwnableInvalidOwner(address(0))
        new EscrowMarketplace(address(permit2), address(0));
    }
    
    // ============ CreateOrder Tests ============
    
    function test_CreateOrder() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            "" // Empty signature for mock
        );
        
        assertEq(orderId, 0);
        assertEq(marketplace.nextOrderId(), 1);
        
        EscrowMarketplace.Order memory order = marketplace.getOrder(orderId);
        assertEq(order.buyer, buyer);
        assertEq(order.seller, seller);
        assertEq(order.token, address(token));
        assertEq(order.amount, ORDER_AMOUNT);
        assertEq(uint(order.status), uint(EscrowMarketplace.OrderStatus.Created));
        assertEq(order.itemDescription, "Test Item");
        
        // Check token balance
        assertEq(token.balanceOf(address(marketplace)), ORDER_AMOUNT);
        assertEq(token.balanceOf(buyer), INITIAL_BALANCE - ORDER_AMOUNT);
    }
    
    function test_CreateOrderEmitsEvent() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.expectEmit(true, true, true, true);
        emit EscrowMarketplace.OrderCreated(0, buyer, seller, address(token), ORDER_AMOUNT, "Test Item");
        
        vm.prank(buyer);
        marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
    }
    
    function test_CreateOrderRevertsOnZeroSeller() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Invalid seller address");
        marketplace.createOrder(
            address(0),
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
    }
    
    function test_CreateOrderRevertsWhenBuyerIsSeller() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Buyer cannot be seller");
        marketplace.createOrder(
            buyer,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
    }
    
    function test_CreateOrderRevertsOnZeroAmount() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            0, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Amount must be greater than 0");
        marketplace.createOrder(
            seller,
            address(token),
            0,
            "Test Item",
            permit,
            ""
        );
    }
    
    function test_CreateOrderRevertsOnEmptyDescription() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Item description required");
        marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "",
            permit,
            ""
        );
    }
    
    function test_CreateOrderRevertsOnTokenMismatch() public {
        MockERC20 wrongToken = new MockERC20();
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Token mismatch");
        marketplace.createOrder(
            seller,
            address(wrongToken),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
    }
    
    function test_CreateOrderRevertsOnAmountMismatch() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Amount mismatch");
        marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT + 1,
            "Test Item",
            permit,
            ""
        );
    }
    
    function test_CreateOrderRevertsOnZeroToken() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Invalid token address");
        marketplace.createOrder(
            seller,
            address(0),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
    }
    
    function test_CreateOrderRevertsOnExpiredPermit() public {
        // Create permit with deadline in the past
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp - 1
        );
        
        vm.prank(buyer);
        vm.expectRevert("Permit expired");
        marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
    }
    
    function test_CreateMultipleOrders() public {
        for (uint i = 0; i < 3; i++) {
            ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
                ORDER_AMOUNT, 
                i, 
                block.timestamp + 1 hours
            );
            
            vm.prank(buyer);
            uint256 orderId = marketplace.createOrder(
                seller,
                address(token),
                ORDER_AMOUNT,
                "Test Item",
                permit,
                ""
            );
            
            assertEq(orderId, i);
        }
        
        assertEq(marketplace.nextOrderId(), 3);
    }
    
    // ============ ReleaseFund Tests ============
    
    function test_ReleaseFund() public {
        // Create order
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
        
        uint256 feeAmount = (ORDER_AMOUNT * marketplace.platformFee()) / marketplace.FEE_DENOMINATOR();
        uint256 sellerAmount = ORDER_AMOUNT - feeAmount;
        
        // Release fund
        vm.prank(buyer);
        marketplace.releaseFund(orderId);
        
        // Check balances
        assertEq(token.balanceOf(seller), sellerAmount);
        assertEq(token.balanceOf(owner), feeAmount);
        assertEq(token.balanceOf(address(marketplace)), 0);
        
        // Check order status
        EscrowMarketplace.Order memory order = marketplace.getOrder(orderId);
        assertEq(uint(order.status), uint(EscrowMarketplace.OrderStatus.Completed));
    }
    
    function test_ReleaseFundEmitsEvent() public {
        // Create order
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
        
        uint256 feeAmount = (ORDER_AMOUNT * marketplace.platformFee()) / marketplace.FEE_DENOMINATOR();
        uint256 sellerAmount = ORDER_AMOUNT - feeAmount;
        
        vm.expectEmit(true, true, false, true);
        emit EscrowMarketplace.FundReleased(orderId, seller, sellerAmount, feeAmount);
        
        vm.prank(buyer);
        marketplace.releaseFund(orderId);
    }
    
    function test_ReleaseFundRevertsOnNonExistentOrder() public {
        vm.prank(buyer);
        vm.expectRevert("Order does not exist");
        marketplace.releaseFund(999);
    }
    
    function test_ReleaseFundRevertsOnNonBuyer() public {
        // Create order
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
        
        // Try to release as seller
        vm.prank(seller);
        vm.expectRevert("Only buyer can call");
        marketplace.releaseFund(orderId);
    }
    
    function test_ReleaseFundRevertsOnCompletedOrder() public {
        // Create and complete order
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
        
        vm.prank(buyer);
        marketplace.releaseFund(orderId);
        
        // Try to release again
        vm.prank(buyer);
        vm.expectRevert("Order already completed");
        marketplace.releaseFund(orderId);
    }
    
    function test_ReleaseFundWithZeroFee() public {
        // Set fee to 0
        vm.prank(owner);
        marketplace.updatePlatformFee(0);
        
        // Create order
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
        
        // Release fund
        vm.prank(buyer);
        marketplace.releaseFund(orderId);
        
        // Check balances - seller gets everything
        assertEq(token.balanceOf(seller), ORDER_AMOUNT);
        assertEq(token.balanceOf(owner), 0);
    }
    
    // ============ UpdatePlatformFee Tests ============
    
    function test_UpdatePlatformFee() public {
        uint256 newFee = 500; // 5%
        
        vm.prank(owner);
        marketplace.updatePlatformFee(newFee);
        
        assertEq(marketplace.platformFee(), newFee);
    }
    
    function test_UpdatePlatformFeeEmitsEvent() public {
        uint256 newFee = 500;
        
        vm.expectEmit(false, false, false, true);
        emit EscrowMarketplace.PlatformFeeUpdated(newFee);
        
        vm.prank(owner);
        marketplace.updatePlatformFee(newFee);
    }
    
    function test_UpdatePlatformFeeRevertsOnNonOwner() public {
        vm.prank(buyer);
        vm.expectRevert();
        marketplace.updatePlatformFee(500);
    }
    
    function test_UpdatePlatformFeeRevertsOnTooHighFee() public {
        vm.prank(owner);
        vm.expectRevert("Fee too high");
        marketplace.updatePlatformFee(1001); // > 10%
    }
    
    function test_UpdatePlatformFeeMaxAllowed() public {
        vm.prank(owner);
        marketplace.updatePlatformFee(1000); // 10% - should work
        assertEq(marketplace.platformFee(), 1000);
    }
    
    // ============ GetOrder Tests ============
    
    function test_GetOrder() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
        
        EscrowMarketplace.Order memory order = marketplace.getOrder(orderId);
        
        assertEq(order.buyer, buyer);
        assertEq(order.seller, seller);
        assertEq(order.token, address(token));
        assertEq(order.amount, ORDER_AMOUNT);
        assertEq(uint(order.status), uint(EscrowMarketplace.OrderStatus.Created));
        assertEq(order.itemDescription, "Test Item");
        assertGt(order.createdAt, 0);
    }
    
    function test_GetOrderRevertsOnNonExistent() public {
        vm.expectRevert("Order does not exist");
        marketplace.getOrder(999);
    }
    
    // ============ EmergencyWithdraw Tests ============
    
    function test_EmergencyWithdraw() public {
        // Create order to have tokens in contract
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
        
        uint256 withdrawAmount = ORDER_AMOUNT / 2;
        
        vm.prank(owner);
        marketplace.emergencyWithdraw(address(token), withdrawAmount);
        
        assertEq(token.balanceOf(owner), withdrawAmount);
        assertEq(token.balanceOf(address(marketplace)), ORDER_AMOUNT - withdrawAmount);
    }
    
    function test_EmergencyWithdrawRevertsOnNonOwner() public {
        vm.prank(buyer);
        vm.expectRevert();
        marketplace.emergencyWithdraw(address(token), 100);
    }
    
    // ============ Fuzz Tests ============
    
    function testFuzz_CreateOrderAmount(uint128 amount) public {
        vm.assume(amount > 0);
        vm.assume(amount <= INITIAL_BALANCE);
        
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            amount, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            amount,
            "Test Item",
            permit,
            ""
        );
        
        EscrowMarketplace.Order memory order = marketplace.getOrder(orderId);
        assertEq(order.amount, amount);
        assertEq(token.balanceOf(address(marketplace)), amount);
    }
    
    function testFuzz_PlatformFee(uint16 fee) public {
        vm.assume(fee <= 1000); // Max 10%
        
        vm.prank(owner);
        marketplace.updatePlatformFee(fee);
        
        assertEq(marketplace.platformFee(), fee);
    }
    
    function testFuzz_ReleaseFundCalculatesFeeCorrectly(uint128 amount, uint16 fee) public {
        vm.assume(amount > 0);
        vm.assume(amount <= INITIAL_BALANCE);
        vm.assume(fee <= 1000);
        
        // Set fee
        vm.prank(owner);
        marketplace.updatePlatformFee(fee);
        
        // Create order
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            amount, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            amount,
            "Test Item",
            permit,
            ""
        );
        
        // Release fund
        vm.prank(buyer);
        marketplace.releaseFund(orderId);
        
        uint256 expectedFee = (amount * fee) / marketplace.FEE_DENOMINATOR();
        uint256 expectedSellerAmount = amount - expectedFee;
        
        assertEq(token.balanceOf(seller), expectedSellerAmount);
        assertEq(token.balanceOf(owner), expectedFee);
    }
    
    // ============ CreateListing Tests ============
    
    function test_CreateListing() public {
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        assertEq(listingId, 0);
        assertEq(marketplace.nextOrderId(), 1);
        
        EscrowMarketplace.Order memory listing = marketplace.getOrder(listingId);
        assertEq(listing.buyer, address(0)); // buyer 應該是 0x0
        assertEq(listing.seller, seller);
        assertEq(listing.token, address(token));
        assertEq(listing.amount, ORDER_AMOUNT);
        assertEq(uint(listing.status), uint(EscrowMarketplace.OrderStatus.Listed));
        assertEq(listing.itemDescription, "iPhone 15 Pro");
        assertGt(listing.createdAt, 0);
        
        // 確認沒有轉移資金
        assertEq(token.balanceOf(address(marketplace)), 0);
    }
    
    function test_CreateListingEmitsEvent() public {
        vm.expectEmit(true, true, false, true);
        emit EscrowMarketplace.ListingCreated(0, seller, address(token), ORDER_AMOUNT, "iPhone 15 Pro");
        
        vm.prank(seller);
        marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
    }
    
    function test_CreateListingRevertsOnZeroToken() public {
        vm.prank(seller);
        vm.expectRevert("Invalid token address");
        marketplace.createListing(
            address(0),
            ORDER_AMOUNT,
            "Test Item"
        );
    }
    
    function test_CreateListingRevertsOnZeroPrice() public {
        vm.prank(seller);
        vm.expectRevert("Price must be greater than 0");
        marketplace.createListing(
            address(token),
            0,
            "Test Item"
        );
    }
    
    function test_CreateListingRevertsOnEmptyDescription() public {
        vm.prank(seller);
        vm.expectRevert("Item description required");
        marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            ""
        );
    }
    
    function test_CreateMultipleListings() public {
        for (uint i = 0; i < 3; i++) {
            vm.prank(seller);
            uint256 listingId = marketplace.createListing(
                address(token),
                ORDER_AMOUNT * (i + 1),
                string(abi.encodePacked("Item ", i))
            );
            
            assertEq(listingId, i);
        }
        
        assertEq(marketplace.nextOrderId(), 3);
    }
    
    // ============ BuyListing Tests ============
    
    function test_BuyListing() public {
        // Seller 先上架
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        // Buyer 購買
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        marketplace.buyListing(listingId, permit, "");
        
        // 檢查訂單狀態
        EscrowMarketplace.Order memory order = marketplace.getOrder(listingId);
        assertEq(order.buyer, buyer); // buyer 已更新
        assertEq(order.seller, seller);
        assertEq(uint(order.status), uint(EscrowMarketplace.OrderStatus.Created)); // 狀態變為 Created
        
        // 檢查資金已轉移
        assertEq(token.balanceOf(address(marketplace)), ORDER_AMOUNT);
        assertEq(token.balanceOf(buyer), INITIAL_BALANCE - ORDER_AMOUNT);
    }
    
    function test_BuyListingEmitsEvent() public {
        // Seller 先上架
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        // Buyer 購買
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.expectEmit(true, true, true, true);
        emit EscrowMarketplace.ListingPurchased(listingId, buyer, seller, ORDER_AMOUNT);
        
        vm.prank(buyer);
        marketplace.buyListing(listingId, permit, "");
    }
    
    function test_BuyListingRevertsOnNonExistentListing() public {
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Order does not exist");
        marketplace.buyListing(999, permit, "");
    }
    
    function test_BuyListingRevertsOnNotListed() public {
        // 創建一個已購買的訂單（非 Listed 狀態）
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Test Item",
            permit,
            ""
        );
        
        // 嘗試購買（但這不是 listing）
        ISignatureTransfer.PermitTransferFrom memory permitBuy = _createPermit(
            ORDER_AMOUNT, 
            1, 
            block.timestamp + 1 hours
        );
        
        address buyer2 = address(4);
        token.mint(buyer2, INITIAL_BALANCE);
        vm.prank(buyer2);
        token.approve(address(permit2), type(uint256).max);
        
        vm.prank(buyer2);
        vm.expectRevert("Not an active listing");
        marketplace.buyListing(orderId, permitBuy, "");
    }
    
    function test_BuyListingRevertsOnAlreadyPurchased() public {
        // Seller 上架
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        // Buyer 1 購買
        ISignatureTransfer.PermitTransferFrom memory permit1 = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        marketplace.buyListing(listingId, permit1, "");
        
        // Buyer 2 嘗試購買同一個商品
        address buyer2 = address(4);
        token.mint(buyer2, INITIAL_BALANCE);
        vm.prank(buyer2);
        token.approve(address(permit2), type(uint256).max);
        
        ISignatureTransfer.PermitTransferFrom memory permitBuy2 = _createPermit(
            ORDER_AMOUNT, 
            1, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer2);
        vm.expectRevert("Not an active listing");
        marketplace.buyListing(listingId, permitBuy2, "");
    }
    
    function test_BuyListingRevertsWhenSellerBuysOwn() public {
        // Seller 上架
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        // Seller 嘗試購買自己的商品
        token.mint(seller, INITIAL_BALANCE);
        vm.prank(seller);
        token.approve(address(permit2), type(uint256).max);
        
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(seller);
        vm.expectRevert("Seller cannot buy own listing");
        marketplace.buyListing(listingId, permit, "");
    }
    
    function test_BuyListingRevertsOnTokenMismatch() public {
        // Seller 上架
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        // 創建不匹配的 permit（不同的 token）
        MockERC20 wrongToken = new MockERC20();
        ISignatureTransfer.PermitTransferFrom memory permit = ISignatureTransfer.PermitTransferFrom({
            permitted: ISignatureTransfer.TokenPermissions({
                token: address(wrongToken),
                amount: ORDER_AMOUNT
            }),
            nonce: 0,
            deadline: block.timestamp + 1 hours
        });
        
        vm.prank(buyer);
        vm.expectRevert("Token mismatch");
        marketplace.buyListing(listingId, permit, "");
    }
    
    function test_BuyListingRevertsOnAmountMismatch() public {
        // Seller 上架
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        // 創建不匹配的 permit（不同的金額）
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT + 1, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        vm.expectRevert("Amount mismatch");
        marketplace.buyListing(listingId, permit, "");
    }
    
    function test_BuyListingRevertsOnExpiredPermit() public {
        // Seller 上架
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        // 創建過期的 permit
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp - 1
        );
        
        vm.prank(buyer);
        vm.expectRevert("Permit expired");
        marketplace.buyListing(listingId, permit, "");
    }
    
    // ============ GetActiveListings Tests ============
    
    function test_GetActiveListings_Empty() public view {
        uint256[] memory listings = marketplace.getActiveListings();
        assertEq(listings.length, 0);
    }
    
    function test_GetActiveListings_Single() public {
        // 創建一個 listing
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        uint256[] memory listings = marketplace.getActiveListings();
        assertEq(listings.length, 1);
        assertEq(listings[0], listingId);
    }
    
    function test_GetActiveListings_Multiple() public {
        // 創建多個 listings
        for (uint i = 0; i < 3; i++) {
            vm.prank(seller);
            marketplace.createListing(
                address(token),
                ORDER_AMOUNT * (i + 1),
                string(abi.encodePacked("Item ", i))
            );
        }
        
        uint256[] memory listings = marketplace.getActiveListings();
        assertEq(listings.length, 3);
        assertEq(listings[0], 0);
        assertEq(listings[1], 1);
        assertEq(listings[2], 2);
    }
    
    function test_GetActiveListings_ExcludesPurchased() public {
        // 創建 3 個 listings
        vm.prank(seller);
        uint256 listing1 = marketplace.createListing(address(token), ORDER_AMOUNT, "Item 1");
        
        vm.prank(seller);
        uint256 listing2 = marketplace.createListing(address(token), ORDER_AMOUNT, "Item 2");
        
        vm.prank(seller);
        uint256 listing3 = marketplace.createListing(address(token), ORDER_AMOUNT, "Item 3");
        
        // 購買第 2 個 listing
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        marketplace.buyListing(listing2, permit, "");
        
        // 查詢應該只返回 listing1 和 listing3
        uint256[] memory listings = marketplace.getActiveListings();
        assertEq(listings.length, 2);
        assertEq(listings[0], listing1);
        assertEq(listings[1], listing3);
    }
    
    function test_GetActiveListings_ExcludesCompleted() public {
        // 創建並完成整個流程
        vm.prank(seller);
        uint256 listing1 = marketplace.createListing(address(token), ORDER_AMOUNT, "Item 1");
        
        vm.prank(seller);
        uint256 listing2 = marketplace.createListing(address(token), ORDER_AMOUNT, "Item 2");
        
        // 購買 listing1
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        marketplace.buyListing(listing1, permit, "");
        
        // 完成 listing1
        vm.prank(buyer);
        marketplace.releaseFund(listing1);
        
        // 應該只返回 listing2
        uint256[] memory listings = marketplace.getActiveListings();
        assertEq(listings.length, 1);
        assertEq(listings[0], listing2);
    }
    
    function test_GetActiveListings_ExcludesNormalOrders() public {
        // 創建一個 listing
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(address(token), ORDER_AMOUNT, "Listing");
        
        // 創建一個普通訂單（使用 createOrder）
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Normal Order",
            permit,
            ""
        );
        
        // 應該只返回 listing，不包含普通訂單
        uint256[] memory listings = marketplace.getActiveListings();
        assertEq(listings.length, 1);
        assertEq(listings[0], listingId);
    }
    
    // ============ Integration Tests - Full Listing Flow ============
    
    function test_FullListingFlow() public {
        // 1. Seller 上架商品
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            ORDER_AMOUNT,
            "iPhone 15 Pro"
        );
        
        // 驗證上架狀態
        EscrowMarketplace.Order memory listing = marketplace.getOrder(listingId);
        assertEq(listing.buyer, address(0));
        assertEq(uint(listing.status), uint(EscrowMarketplace.OrderStatus.Listed));
        
        // 2. Buyer 購買
        ISignatureTransfer.PermitTransferFrom memory permit = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        marketplace.buyListing(listingId, permit, "");
        
        // 驗證購買後狀態
        EscrowMarketplace.Order memory order = marketplace.getOrder(listingId);
        assertEq(order.buyer, buyer);
        assertEq(uint(order.status), uint(EscrowMarketplace.OrderStatus.Created));
        assertEq(token.balanceOf(address(marketplace)), ORDER_AMOUNT);
        
        // 3. Buyer 確認收貨並釋放資金
        vm.prank(buyer);
        marketplace.releaseFund(listingId);
        
        // 驗證完成狀態
        EscrowMarketplace.Order memory completedOrder = marketplace.getOrder(listingId);
        assertEq(uint(completedOrder.status), uint(EscrowMarketplace.OrderStatus.Completed));
        
        uint256 feeAmount = (ORDER_AMOUNT * marketplace.platformFee()) / marketplace.FEE_DENOMINATOR();
        uint256 sellerAmount = ORDER_AMOUNT - feeAmount;
        
        assertEq(token.balanceOf(seller), sellerAmount);
        assertEq(token.balanceOf(owner), feeAmount);
        assertEq(token.balanceOf(address(marketplace)), 0);
    }
    
    function test_MixedOrdersAndListings() public {
        // 創建一個 listing
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(address(token), ORDER_AMOUNT, "Listing");
        
        // 創建一個普通訂單
        ISignatureTransfer.PermitTransferFrom memory permit1 = _createPermit(
            ORDER_AMOUNT, 
            0, 
            block.timestamp + 1 hours
        );
        
        vm.prank(buyer);
        uint256 orderId = marketplace.createOrder(
            seller,
            address(token),
            ORDER_AMOUNT,
            "Normal Order",
            permit1,
            ""
        );
        
        // 驗證兩種訂單類型共存
        assertEq(marketplace.nextOrderId(), 2);
        
        EscrowMarketplace.Order memory listing = marketplace.getOrder(listingId);
        assertEq(uint(listing.status), uint(EscrowMarketplace.OrderStatus.Listed));
        assertEq(listing.buyer, address(0));
        
        EscrowMarketplace.Order memory order = marketplace.getOrder(orderId);
        assertEq(uint(order.status), uint(EscrowMarketplace.OrderStatus.Created));
        assertEq(order.buyer, buyer);
        
        // 只有 listing 會出現在 active listings 中
        uint256[] memory listings = marketplace.getActiveListings();
        assertEq(listings.length, 1);
        assertEq(listings[0], listingId);
    }
    
    // ============ Fuzz Tests for Listing ============
    
    function testFuzz_CreateListingPrice(uint128 price) public {
        vm.assume(price > 0);
        
        vm.prank(seller);
        uint256 listingId = marketplace.createListing(
            address(token),
            price,
            "Test Item"
        );
        
        EscrowMarketplace.Order memory listing = marketplace.getOrder(listingId);
        assertEq(listing.amount, price);
        assertEq(uint(listing.status), uint(EscrowMarketplace.OrderStatus.Listed));
    }
}