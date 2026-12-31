// Copyright (c) 2025-2026 Gateway Dynamic Software, LLC. All rights reserved.
//
// How ios.mm reaches AeroRefStore.swift. The class is looked up by name when it's needed, so
// this takes no bridging header, and liblove still builds without the Swift file.

#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@protocol AeroRefStoreAPI <NSObject>
+ (id<AeroRefStoreAPI>)shared;
- (BOOL)canMakePayments;
- (void)requestProducts:(NSArray<NSString *> *)ids;
- (void)purchase:(NSString *)productId;
- (void)restorePurchases;
- (nullable NSArray<NSDictionary<NSString *, NSString *> *> *)pollProducts;
- (nullable NSDictionary<NSString *, NSString *> *)pollEvent;
@end

// nil if AeroRefStore.swift isn't in the app.
static inline id<AeroRefStoreAPI> _Nullable AeroRefStoreShared(void)
{
	Class<AeroRefStoreAPI> store = (Class<AeroRefStoreAPI>) NSClassFromString(@"AeroRefStore");
	return store != nil ? [store shared] : nil;
}

NS_ASSUME_NONNULL_END
