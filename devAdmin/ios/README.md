# AeroRef's StoreKit 2 bridge

`AeroRefStore.swift` replaces the StoreKit 1 code in the LÖVE project's `src/common/ios.mm`. The Lua
functions (`love.system.iap...`) keep their names, so `System.cpp` and `wrap_System.cpp` shouldn't need changes.
This folder is named `devAdmin` because `gds love2d -pack` leaves that out of the app.

Status: checked on Linux against a stand-in for StoreKit. Not yet built in Xcode or run on a device.

## Install, on the Mac
1. Commit or back up `~/softDev/love2d_AeroRef` first.
2. Copy `AeroRefStore.swift` and `AeroRefStore.h` into `src/common/`.
3. In `love.xcodeproj`, add `AeroRefStore.swift` to the **love-ios** target only. If Xcode offers a
   bridging header, choose **Don't Create**. `StoreKit.framework` is already linked.
4. In `ios.mm`, `#import "AeroRefStore.h"` and delete the StoreKit 1 code: the `SKProductsRequest`
   delegate, the `SKPaymentTransactionObserver` and the `+load` that installs it (`LoveIAPAutoObserver`),
   and its queues. Both at once would each report every purchase.
5. Give each `iap` function there the matching call, keeping its current signature:

   | Function | Call |
   |---|---|
   | `iapCanMakePayments` | `[AeroRefStoreShared() canMakePayments]` |
   | `iapRequestProducts` | `requestProducts:` with an `NSArray` of the ids |
   | `iapPurchase` | `purchase:` |
   | `iapRestorePurchases` | `restorePurchases` |
   | `iapPollProductsResult` | `pollProducts`: `id`, `title` and `price` of each; nil means none waiting |
   | `iapPollTransaction` | `pollEvent`: `status`, `productId` and `errorMessage`; nil means none waiting |

6. Check that `iapPollTransaction` in `wrap_System.cpp` passes any status string through to Lua unchanged.
   Three are new: `entitlements`, `pending` and `restorecancelled`.

`entitlements` lists everything the user owns, as product ids separated by commas in `productId`. It
comes at launch and after every purchase, refund, restore and Family Sharing change. An empty one means they own
nothing. `_applyOwnedProducts` in `main.lua` locks and unlocks systems to match.

## Test, with `AeroRef.storekit` selected in the scheme
Use Debug > StoreKit > Manage Transactions for the refunds.
- [ ] Buy one system: it opens, and is still unlocked after a relaunch
- [ ] Build something in it, then refund it while the app is open: it turns view only and keeps the work
- [ ] Refund it while the app is closed: it's view only at the next launch
- [ ] Buy it again: editing comes back
- [ ] Buy one system and the bundle, then refund the one: it stays unlocked
- [ ] Cancel a purchase: nothing is shown
- [ ] Ask to Buy (Editor > Enable Ask to Buy): it says it's waiting for approval, and unlocks once approved
- [ ] Delete the app and reinstall it: purchases come back with no sign-in prompt
- [ ] RESTORE PURCHASES in Settings: "Restore complete."
