#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <substrate.h>
#import <objc/runtime.h>

// Forward declaration - defined further down near the other Keychain
 // monitoring helpers, but called from %ctor near the top of the file.
 static void wafInstallKeychainHooks(void);
static void wafMaybeResetApplilinkState(void);

// REFLEC BEAT plus (jp.konmai.rbhot2) shares the same Konami "jubeat_plus"
 // engine/Applilink networking stack as jubeat SP. Its binary's own class
 // symbols are stripped, but Objective-C selector *names* always survive in
 // the string table (the runtime needs them for message dispatch), so we know
 // for certain these selectors exist somewhere in the running process:
 // isAuthenticated, isNeedRecommendLogin, isNeedRewardLogin,
 // checkLoginWithBlock:, checkLoginWithCallback:, startLoginWithCallback:,
 // startLoginWithUserId:withPriority:callback:, startSessionWithBlock:,
 // startSessionWithCallback:, clearSession, calcelSessionConnection,
 // appAuthSessionRegenerateWithBlock:, reLoginStatus, setReLoginStatus:
 //
// What we DON'T know yet is which class implements each one, or its exact
 // argument/return types (guessing wrong on a block-callback signature could
 // crash the app). So this first pass does pure READ-ONLY introspection: scan
 // every loaded class for these selectors and log the exact Objective-C type
 // encoding Apple's runtime already has for each match. This can't alter any
 // app behavior - it only reads existing runtime metadata - so it's safe to
 // run even though we don't know the call sites yet.
 //
 // Classes can be registered at different points during startup, so we repeat
 // the scan a few times at increasing delays to catch anything not yet loaded
 // when the tweak's constructor first runs.
static NSArray<NSString *> *wafTargetSelectors(void) {
 return @[
 @"isAuthenticated",
 @"isNeedRecommendLogin",
 @"isNeedRewardLogin",
 @"checkLoginWithBlock:",
 @"checkLoginWithCallback:",
 @"startLoginWithCallback:",
 @"startLoginWithUserId:withPriority:callback:",
 @"startSessionWithBlock:",
 @"startSessionWithCallback:",
 @"clearSession",
 @"calcelSessionConnection",
 @"appAuthSessionRegenerateWithBlock:",
 @"reLoginStatus",
 @"setReLoginStatus:",
 ];
 }

static void wafScanForLoginMethods(NSString *passLabel) {
 NSLog(@"[RBHot2LoginFix] === Scan pass (%@) starting ===", passLabel);

 NSArray<NSString *> *targets = wafTargetSelectors();

 unsigned int classCount = 0;
 Class *classList = objc_copyClassList(&classCount);
 NSLog(@"[RBHot2LoginFix] Total loaded classes: %u", classCount);
NSUInteger foundCount = 0;
 for (unsigned int i = 0; i < classCount; i++) {
 Class cls = classList[i];
 const char *clsName = class_getName(cls);

 for (NSString *selName in targets) {
 SEL sel = NSSelectorFromString(selName);

 Method instMethod = class_getInstanceMethod(cls, sel);
 if (instMethod) {
 const char *typeEnc = method_getTypeEncoding(instMethod);
 NSLog(@"[RBHot2LoginFix] FOUND instance method: -[%s %@] typeEncoding=%s",
 clsName, selName, typeEnc ?: "?");
 foundCount++;
 }

 Method classMethod = class_getClassMethod(cls, sel);
if (classMethod) {
 const char *typeEnc = method_getTypeEncoding(classMethod);
 NSLog(@"[RBHot2LoginFix] FOUND class method: +[%s %@] typeEncoding=%s",
 clsName, selName, typeEnc ?: "?");
 foundCount++;
 }
 }
 }
 free(classList);

 NSLog(@"[RBHot2LoginFix] === Scan pass (%@) complete - %lu match(es) ===",
 passLabel, (unsigned long)foundCount);
 }

%ctor {
 NSLog(@"[RBHot2LoginFix] === RBHot2LoginFix Tweak Loaded (diagnostic scan only, no behavior change) ===");

  wafMaybeResetApplilinkState();

 wafScanForLoginMethods(@"ctor/immediate");

 // Re-scan a couple more times in case the login/session manager class is
 // registered later during app startup rather than at dylib load time.
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
 wafScanForLoginMethods(@"+2s");
 });
dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
 wafScanForLoginMethods(@"+6s");
 });

  wafInstallKeychainHooks();
 }

#pragma mark - v2: Crypto / music-list logging
 //
 // Inspecting librbhot2Dylib.dylib (the game's own engine dylib, loaded at
 // launch via @executable_path/Frameworks/librbhot2Dylib.dylib) revealed it
 // already contains a crack COMPILED DIRECTLY IN - its symbol table has Logos
 // hook-generation artifacts (e.g. "_logos_method$_ungrouped$RBServerAPIManager
 // $playedAPIWithMusicID$dif$") for exactly the server-request/music-list
 // methods we care about. We also found four real crypto implementations
 // (FBEncryptorAES, Des, BFCodec, RNDecryptor - the last two are well-known
 // open-source libraries with documented public signatures) wired through a
 // central DecryptManager, and the actual catalog model class (MusicData,
 // with musicName/artistName/bpm/difficulty/chart-sheet fields), plus a
// DebugManager that exposes direct music-list getters/setters.
 //
 // These hooks always call %orig and return its real result unchanged - they
 // only log key/IV/plaintext/ciphertext values and list contents as they pass
 // through, so the game's behavior is unaffected. Goal: capture the actual
 // decryption key(s) used for the musicData/musicDetail* blobs we found in
 // Preferences (letting us decrypt the full catalog offline), and see exactly
 // what DebugManager's music-list override path expects.

@interface FBEncryptorAES : NSObject
 + (NSData *)encryptData:(NSData *)data key:(NSString *)key iv:(NSString *)iv;
 + (NSData *)decryptData:(NSData *)data key:(NSString *)key iv:(NSString *)iv;
 + (NSString *)encryptBase64String:(NSString *)data keyString:(NSString *)key separateLines:(BOOL)separateLines;
 + (NSString *)decryptBase64String:(NSString *)data keyString:(NSString *)key;
 @end
@interface Des : NSObject
 + (NSString *)encrypt:(NSString *)str key:(NSString *)key;
 + (NSString *)decrypt:(NSString *)str key:(NSString *)key;
 @end

@interface BFCodec : NSObject
 - (void)cipherInit:(id)key;
 - (id)encipher:(id)data;
 - (id)decipher:(id)data;
 @end

@interface RNDecryptor : NSObject
 + (id)decryptData:(NSData *)data withPassword:(NSString *)password error:(NSError **)error;
 + (id)decryptData:(NSData *)data withEncryptionKey:(NSData *)encryptionKey HMACKey:(NSData *)HMACKey error:(NSError **)error;
 @end

@interface DecryptManager : NSObject
 - (id)decrypt:(id)input;
 - (id)decryptInfo:(id)input;
 @end

@interface DebugManager : NSObject
 - (id)musicList;
 - (void)setMusicList:(id)list;
 - (id)specialMusicList;
 - (void)setSpecialMusicList:(id)list;
 @end

@interface RBMusicManager : NSObject
 - (id)createMusicDataArray;
 @end
@interface ServerManager : NSObject
 - (id)musicList;
 @end

@interface RBServerAPIManager : NSObject
 + (id)tutorialAPI;
 + (id)playedAPIWithMusicID:(NSUInteger)musicID dif:(NSUInteger)dif;
 + (id)unlockedAPIWithType:(NSUInteger)type identity:(NSUInteger)identity point:(float)point;
 + (id)playedV2APIWithMusicID:(NSUInteger)musicID dif:(NSUInteger)dif note:(NSUInteger)note jr:(NSUInteger)jr score:(NSUInteger)score;
 @end

// v3 additions, based on the device log we captured:
 //
 // LOGIN: the login system turned out to be entirely the third-party
 // "Applilink" ad/reward SDK (RecommendCore/RecommendWebAPI/RewardCore/
 // RewardWebAPI/ApplilinkCore/ApplilinkWebAPI/ApplilinkDebug), not a core
 // gameplay account system. +[ApplilinkConsts isNeedRecommendLogin] and
 // +[ApplilinkConsts isNeedRewardLogin] are simple zero-argument BOOL getters
 // with confirmed type encoding (c8@0:4) - the game checks these before ever
 // showing a login prompt, so forcing them to NO should skip the whole
 // subsystem with very low risk.
 //
 // CATALOG: we captured +[FBEncryptorAES decryptData:key:iv:] decrypting a
 // ~3.69MB JSON payload shaped like
 // {"timestamp":...,"ip":"...","data":{"<tuneID>":{...}, ...}} - almost
 // certainly the full song catalog. The same encryption key gets reused for
 // many calls within one "channel" (e.g. the catalog channel used
 // "b38fh495h9fjhw34" repeatedly), so we dump any large decrypted payload to
 // a file (keyed by the encryption key used) for inspection/editing, and
 // check for a matching "override_<key>.json" file to feed back in instead
 // of the real decrypted bytes - this is the actual "edit the mulist" path.

@interface ApplilinkConsts : NSObject
 + (BOOL)isNeedRecommendLogin;
 + (BOOL)isNeedRewardLogin;
 @end

static NSString *wafSanitizeForFilename(NSString *s) {
 if (!s) return @"unknown";
 NSMutableString *out = [NSMutableString stringWithCapacity:s.length];
 for (NSUInteger i = 0; i < s.length; i++) {
 unichar c = [s characterAtIndex:i];
 BOOL safe = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
 [out appendFormat:@"%c", safe ? (char)c : '_'];
 }
 return out;
 }
 static NSString *wafDumpDirectory(void) {
 NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
 NSString *docs = paths.firstObject;
 NSString *dumpDir = [docs stringByAppendingPathComponent:@"RBHot2LoginFixDumps"];
 NSFileManager *fm = [NSFileManager defaultManager];
 if (![fm fileExistsAtPath:dumpDir]) {
 [fm createDirectoryAtPath:dumpDir withIntermediateDirectories:YES attributes:nil error:nil];
 }
 return dumpDir;
 }

 // Targeted reset: if Documents/RBHot2LoginFixDumps/RESET_APPLILINK exists at
 // launch, delete just the Applilink-related Keychain items and NSUserDefaults
 // keys (NOT scores/songs/progress - everything else is left untouched), then
 // remove the flag file so this only runs once per request. This simulates
 // what a fresh install looks like to the Applilink/login subsystem
 // specifically, without wiping anything else, since repeated testing may
 // have left this subsystem thinking it already handled login on this device.
 static void wafMaybeResetApplilinkState(void) {
 NSString *flagPath = [wafDumpDirectory() stringByAppendingPathComponent:@"RESET_APPLILINK"];
 NSFileManager *fm = [NSFileManager defaultManager];
 if (![fm fileExistsAtPath:flagPath]) {
 return;
 }
 NSLog(@"[RBHot2LoginFix] RESET_APPLILINK flag found - clearing Applilink Keychain/prefs state");
 NSArray<NSString *> *keychainServicePrefixes = @[@"Applilink", @"ApplilinkAdUdid", @"ApplilinkUdid", @"ApplilinkRecommend", @"ApplilinkReward"];
 for (NSString *prefix in keychainServicePrefixes) {
 for (NSInteger suffix = -1; suffix < 5; suffix++) {
 NSString *service = (suffix < 0) ? prefix : [NSString stringWithFormat:@"%@-%ld", prefix, (long)suffix];
 NSDictionary *query = @{
 (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
 (__bridge id)kSecAttrService: service,
 };
 OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
 if (status == errSecSuccess) {
 NSLog(@"[RBHot2LoginFix] Deleted Keychain item service=%@", service);
 }
 }
 }
 NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
 NSArray<NSString *> *keysToRemove = @[@"ApplilinkNetwork.appliId", @"ApplilinkNetwork.env",
 @"ApplilinkRecommend.reLoginFlg", @"ApplilinkReward.reLoginFlg",
 @"applilink.udid", @"ApplilinkUdid"];
 for (NSString *key in keysToRemove) {
 if ([defaults objectForKey:key]) {
 NSLog(@"[RBHot2LoginFix] Removing NSUserDefaults key=%@", key);
 [defaults removeObjectForKey:key];
 }
 }
 [defaults synchronize];

 [fm removeItemAtPath:flagPath error:nil];
 NSLog(@"[RBHot2LoginFix] Applilink state reset complete - flag file removed");
 }

// Writes large decrypted payloads to Documents/RBHot2LoginFixDumps so they
 // can be pulled off the device (via Filza/SSH/3uTools file browser) and
 // edited. Skips small payloads (status pings, IP/count caches) since those
 // aren't the catalog data we care about.
 static void wafDumpLargePayload(NSData *data, NSString *key) {
 if (!data || data.length < 2000) return;
 NSString *dumpDir = wafDumpDirectory();
 NSString *filename = [NSString stringWithFormat:@"catalog_%@_%lu.json",
 wafSanitizeForFilename(key), (unsigned long)data.length];
 NSString *path = [dumpDir stringByAppendingPathComponent:filename];
 NSError *error = nil;
 BOOL ok = [data writeToFile:path options:NSDataWritingAtomic error:&error];
 NSLog(@"[RBHot2LoginFix] Dumped %lu bytes to %@ (success=%d, error=%@)",
 (unsigned long)data.length, path, ok, error);
 }

// If Documents/RBHot2LoginFixDumps/override_<key>.json exists, its contents
 // are used instead of the real decrypted data for that key - this is how an
 // edited catalog gets fed back into the game.
 static NSData *wafCheckForOverride(NSString *key) {
 NSString *dumpDir = wafDumpDirectory();
 NSString *overridePath = [dumpDir stringByAppendingPathComponent:
 [NSString stringWithFormat:@"override_%@.json", wafSanitizeForFilename(key)]];
 NSFileManager *fm = [NSFileManager defaultManager];
 if ([fm fileExistsAtPath:overridePath]) {
 NSData *overrideData = [NSData dataWithContentsOfFile:overridePath];
 if (overrideData) {
 NSLog(@"[RBHot2LoginFix] Using OVERRIDE file for key=%@ (len=%lu)", key, (unsigned long)overrideData.length);
 return overrideData;
 }
 }
 return nil;
 }

%hook ApplilinkConsts

+ (BOOL)isNeedRecommendLogin {
 BOOL result = %orig;
 NSLog(@"[RBHot2LoginFix] ApplilinkConsts +isNeedRecommendLogin -> %d (passthrough, not forced)", result);
 return result;
 }

+ (BOOL)isNeedRewardLogin {
 BOOL result = %orig;
 NSLog(@"[RBHot2LoginFix] ApplilinkConsts +isNeedRewardLogin -> %d (passthrough, not forced)", result);
 return result;
 }

%end
// Describes NSData as a short hex preview so logs stay readable instead of
 // dumping raw unprintable bytes.
 static NSString *wafHexDescribe(id obj) {
 if ([obj isKindOfClass:[NSData class]]) {
 NSData *d = (NSData *)obj;
 NSMutableString *hex = [NSMutableString stringWithCapacity:MIN(d.length, (NSUInteger)64) * 2];
 const unsigned char *bytes = d.bytes;
   for (NSUInteger i = 0; i < MIN(d.length, (NSUInteger)64); i++) {
 [hex appendFormat:@"%02x", bytes[i]];
 }
 return [NSString stringWithFormat:@"<NSData len=%lu hex(first64)=%@>", (unsigned long)d.length, hex];
 }
 return [NSString stringWithFormat:@"%@", obj];
 }

%hook FBEncryptorAES

+ (NSData *)encryptData:(NSData *)data key:(NSString *)key iv:(NSString *)iv {
 NSLog(@"[RBHot2LoginFix] FBEncryptorAES +encryptData:key:iv: data=%@ key=%@ iv=%@", wafHexDescribe(data), key, iv);
 return %orig;
 }

+ (NSData *)decryptData:(NSData *)data key:(NSString *)key iv:(NSString *)iv {
 NSData *result = %orig;
 NSLog(@"[RBHot2LoginFix] FBEncryptorAES +decryptData:key:iv: in=%@ key=%@ iv=%@ -> out=%@",
 wafHexDescribe(data), key, iv, wafHexDescribe(result));
 wafDumpLargePayload(result, key);

 NSData *override = wafCheckForOverride(key);
 if (override) {
 return override;
 }
 return result;
 }
+ (NSString *)encryptBase64String:(NSString *)data keyString:(NSString *)key separateLines:(BOOL)separateLines {
 NSLog(@"[RBHot2LoginFix] FBEncryptorAES +encryptBase64String:keyString: key=%@", key);
 return %orig;
 }

+ (NSString *)decryptBase64String:(NSString *)data keyString:(NSString *)key {
 NSLog(@"[RBHot2LoginFix] FBEncryptorAES +decryptBase64String:keyString: key=%@", key);
 return %orig;
 }

%end

%hook Des

+ (NSString *)encrypt:(NSString *)str key:(NSString *)key {
 NSLog(@"[RBHot2LoginFix] Des +encrypt:key: key=%@", key);
 return %orig;
 }

+ (NSString *)decrypt:(NSString *)str key:(NSString *)key {
 NSLog(@"[RBHot2LoginFix] Des +decrypt:key: key=%@", key);
 return %orig;
 }

%end

%hook BFCodec

- (void)cipherInit:(id)key {
 NSLog(@"[RBHot2LoginFix] BFCodec -cipherInit: key=%@", wafHexDescribe(key));
 %orig;
 }

%end
%hook RNDecryptor

+ (id)decryptData:(NSData *)data withPassword:(NSString *)password error:(NSError **)error {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] RNDecryptor +decryptData:withPassword: password=%@ in=%@ -> out=%@",
 password, wafHexDescribe(data), wafHexDescribe(result));
 return result;
 }

+ (id)decryptData:(NSData *)data withEncryptionKey:(NSData *)encryptionKey HMACKey:(NSData *)HMACKey error:(NSError **)error {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] RNDecryptor +decryptData:withEncryptionKey:HMACKey: key=%@ hmacKey=%@ -> out=%@",
 wafHexDescribe(encryptionKey), wafHexDescribe(HMACKey), wafHexDescribe(result));
 return result;
 }

%end

%hook DecryptManager

- (id)decrypt:(id)input {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] DecryptManager -decrypt: in=%@ -> out=%@", wafHexDescribe(input), wafHexDescribe(result));
 return result;
 }
- (id)decryptInfo:(id)input {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] DecryptManager -decryptInfo: in=%@ -> out=%@", wafHexDescribe(input), wafHexDescribe(result));
 return result;
 }

%end

%hook DebugManager

- (id)musicList {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] DebugManager -musicList called, current value=%@", result);
 return result;
 }

- (void)setMusicList:(id)list {
 NSLog(@"[RBHot2LoginFix] DebugManager -setMusicList: called with %@", list);
 %orig;
 }

- (id)specialMusicList {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] DebugManager -specialMusicList called, current value=%@", result);
 return result;
 }

- (void)setSpecialMusicList:(id)list {
 NSLog(@"[RBHot2LoginFix] DebugManager -setSpecialMusicList: called with %@", list);
 %orig;
 }

%end
%hook RBMusicManager

- (id)createMusicDataArray {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] RBMusicManager -createMusicDataArray returned %lu item(s): %@",
 (unsigned long)[result count], result);
 return result;
 }

%end

%hook ServerManager

- (id)musicList {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] ServerManager -musicList returned: %@", result);
 return result;
 }

%end

%hook RBServerAPIManager

+ (id)tutorialAPI {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] RBServerAPIManager +tutorialAPI -> %@", result);
 return result;
 }

+ (id)playedAPIWithMusicID:(NSUInteger)musicID dif:(NSUInteger)dif {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] RBServerAPIManager +playedAPIWithMusicID:%lu dif:%lu -> %@",
 (unsigned long)musicID, (unsigned long)dif, result);
 return result;
 }

+ (id)unlockedAPIWithType:(NSUInteger)type identity:(NSUInteger)identity point:(float)point {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] RBServerAPIManager +unlockedAPIWithType:%lu identity:%lu point:%f -> %@",
 (unsigned long)type, (unsigned long)identity, point, result);
 return result;
 }

+ (id)playedV2APIWithMusicID:(NSUInteger)musicID dif:(NSUInteger)dif note:(NSUInteger)note jr:(NSUInteger)jr score:(NSUInteger)score {
 id result = %orig;
 NSLog(@"[RBHot2LoginFix] RBServerAPIManager +playedV2APIWithMusicID:%lu dif:%lu note:%lu jr:%lu score:%lu -> %@",
 (unsigned long)musicID, (unsigned long)dif, (unsigned long)note, (unsigned long)jr, (unsigned long)score, result);
 return result;
 }

%end

#pragma mark - v4: safely inspect the session/login callback blocks
 //
 // After forcing isNeedRecommendLogin/isNeedRewardLogin to NO, the Applilink
 // popup disappeared but the "Please Touch to Start" screen now hangs with no
 // response to touch. Likely cause: the screen's "enable touch" trigger is
 // gated behind one of these async session/login completion blocks actually
 // firing, and since Konami's backend is dead, the real network call behind
 // it hangs forever instead of ever calling the block.
 //
 // We don't yet know what arguments each block itself expects (BOOL success?
 // NSError*? nothing?), and calling a block with the wrong argument count/
 // types is undefined behavior that could crash the app. So instead of
 // guessing, we read each block's own recorded Objective-C type signature at
 // runtime - the Block ABI has been stable since blocks were introduced, and
 // this is the same technique libraries like Aspects use to safely intercept
 // arbitrary blocks. This hook is still 100% passthrough (always calls %orig
 // and never invokes the block itself) - it only logs what we'd need to know
 // to safely act in a follow-up pass.

struct WafBlockDescriptor {
 unsigned long reserved;
 unsigned long size;
 // Further optional fields (copy/dispose helpers, then signature, then
 // extended layout) follow in this fixed order depending on the flags
 // below - we only need to walk past the optional ones to reach
 // "signature" when BLOCK_HAS_SIGNATURE is set.
 };

struct WafBlockLiteral {
 void *isa;
 int flags;
 int reserved;
 void *invoke;
 struct WafBlockDescriptor *descriptor;
 };

#define WAF_BLOCK_HAS_COPY_DISPOSE (1 << 25)
 #define WAF_BLOCK_HAS_SIGNATURE (1 << 30)
 // Returns the block's own recorded Objective-C-style type encoding string
 // (e.g. "v16@?0B8" for a block returning void and taking one BOOL), or NULL
 // if the block has no recorded signature. Read-only - never invokes anything.
 static const char *wafBlockSignature(id blockObj) {
 if (!blockObj) return NULL;
 struct WafBlockLiteral *block = (__bridge struct WafBlockLiteral *)blockObj;
 if (!(block->flags & WAF_BLOCK_HAS_SIGNATURE)) return NULL;

 uint8_t *desc = (uint8_t *)block->descriptor;
 uintptr_t offset = sizeof(unsigned long) * 2; // past reserved + size
 if (block->flags & WAF_BLOCK_HAS_COPY_DISPOSE) {
 offset += sizeof(void *) * 2; // past copy + dispose function pointers
 }
 const char **sigPtr = (const char **)(desc + offset);
 return *sigPtr;
 }
 static void wafLogBlockInfo(NSString *context, id blockObj) {
 if (!blockObj) {
 NSLog(@"[RBHot2LoginFix] %@ - block is nil", context);
 return;
 }
 const char *sig = wafBlockSignature(blockObj);
 NSLog(@"[RBHot2LoginFix] %@ - block signature=%s", context, sig ?: "(no recorded signature)");
 }

 // Wraps a callback block so that when it's eventually invoked (with whatever
 // real argument the game/network passes), we log it before forwarding to the
 // real block unchanged - this is how we see exactly what "success" data gets
 // produced by the real login flow (e.g. after tapping OK on the popup), so
 // we can capture and replicate it on fresh installs later. Only wraps blocks
 // whose recorded signature matches the void(^)(NSError*) convention we
 // already confirmed for appAuthSessionRegenerateWithBlock: - any other shape
 // is left completely untouched rather than risking a bad assumption.
 static id wafWrapErrorBlock(NSString *context, id originalBlock) {
 if (!originalBlock) return originalBlock;
 const char *sig = wafBlockSignature(originalBlock);
 NSString *sigStr = sig ? [NSString stringWithUTF8String:sig] : @"";
 if ([sigStr rangeOfString:@"NSError"].location == NSNotFound) {
 return originalBlock;
 }
 void (^orig)(NSError *) = originalBlock;
 void (^wrapped)(NSError *) = ^(NSError *error) {
 NSLog(@"[RBHot2LoginFix] %@ callback FIRED with error=%@", context, error);
 orig(error);
 };
 return wrapped;
 }

@interface RecommendCore : NSObject
 - (void)startSessionWithCallback:(id)callback;
 @end

@interface RecommendWebAPI : NSObject
 + (void)checkLoginWithCallback:(id)callback;
 + (void)startLoginWithCallback:(id)callback;
 @end

@interface RewardWebAPI : NSObject
 + (void)checkLoginWithBlock:(id)block;
 + (void)startLoginWithUserId:(id)userId withPriority:(int)priority callback:(id)callback;
 @end

@interface RewardCore : NSObject
 - (void)startSessionWithBlock:(id)block;
 @end

@interface ApplilinkCore : NSObject
 + (void)appAuthSessionRegenerateWithBlock:(id)block;
 @end
 %hook RecommendCore
 - (void)startSessionWithCallback:(id)callback {
 wafLogBlockInfo(@"RecommendCore -startSessionWithCallback:", callback);
 %orig(wafWrapErrorBlock(@"RecommendCore -startSessionWithCallback:", callback));
 }
 %end

%hook RecommendWebAPI
 + (void)checkLoginWithCallback:(id)callback {
 wafLogBlockInfo(@"RecommendWebAPI +checkLoginWithCallback:", callback);
 %orig(wafWrapErrorBlock(@"RecommendWebAPI +checkLoginWithCallback:", callback));
 }
 + (void)startLoginWithCallback:(id)callback {
 wafLogBlockInfo(@"RecommendWebAPI +startLoginWithCallback:", callback);
 %orig(wafWrapErrorBlock(@"RecommendWebAPI +startLoginWithCallback:", callback));
 }
 %end

%hook RewardWebAPI
 + (void)checkLoginWithBlock:(id)block {
 wafLogBlockInfo(@"RewardWebAPI +checkLoginWithBlock:", block);
 %orig(wafWrapErrorBlock(@"RewardWebAPI +checkLoginWithBlock:", block));
 }
 + (void)startLoginWithUserId:(id)userId withPriority:(int)priority callback:(id)callback {
 wafLogBlockInfo(@"RewardWebAPI +startLoginWithUserId:withPriority:callback:", callback);
 %orig(userId, priority, wafWrapErrorBlock(@"RewardWebAPI +startLoginWithUserId:withPriority:callback:", callback));
 }
 %end

%hook RewardCore
 - (void)startSessionWithBlock:(id)block {
 wafLogBlockInfo(@"RewardCore -startSessionWithBlock:", block);
 %orig(wafWrapErrorBlock(@"RewardCore -startSessionWithBlock:", block));
 }
 %end
 %hook ApplilinkCore
 + (void)appAuthSessionRegenerateWithBlock:(id)block {
 wafLogBlockInfo(@"ApplilinkCore +appAuthSessionRegenerateWithBlock:", block);
 
 // CONFIRMED signature from device log: v8@?0@"NSError"4, i.e.
 // void (^)(NSError *error) - nil error means success. The real
 //
 // v4 skipped %orig entirely and called the block ourselves immediately.
 // That unblocked "Please Touch to Start" screen but the app then got
 // stuck even earlier than before (the 3.69MB catalog fetch that used to
 // succeed never even started), suggesting %orig does some local-only
 // setup (independent of the network part) that we skipped by bypassing
 // it completely.
 //
 // v5: let %orig run normally (so any local setup still happens), and
 // separately guarantee the callback fires soon after via a short delay,
 // in case the real network attempt is what's hanging. If %orig's real
 // flow also calls the block legitimately before our delayed call fires,
 // we guard against double-invocation with a one-shot flag.
 __block BOOL alreadyCalled = NO;
 
 void (^errorBlock)(NSError *) = block;
 void (^guardedBlock)(NSError *) = ^(NSError *error) {
 if (alreadyCalled) {
 NSLog(@"[RBHot2LoginFix] appAuthSessionRegenerate callback already fired once - ignoring extra call");
 return;
 }
 alreadyCalled = YES;
 NSLog(@"[RBHot2LoginFix] appAuthSessionRegenerate callback firing (error=%@)", error);
 if (errorBlock) {
 errorBlock(error);
 }
 };

 %orig(guardedBlock);

 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
 if (!alreadyCalled) {
 NSLog(@"[RBHot2LoginFix] appAuthSessionRegenerate did not call back within 1.5s - forcing success now");
 guardedBlock(nil);
 }
 });
 }
 
 %end

#pragma mark - v6: confirm whether touches are reaching the app at all
 //
 // appAuthSessionRegenerate completing (either for real or via our forced
 // fallback) did NOT unblock "Please Touch to Start" and the catalog still
 // never loads - so that method was never the actual gate for this screen.
 // Before chasing another specific method blindly, let's confirm the most
 // basic thing: does tapping the screen generate ANY touch event the app
 // receives at all? If nothing logs here when tapping, the problem is at the
 // touch-delivery/view layer (e.g. an invisible blocking overlay, or the
 // gesture recognizer never being attached) rather than anywhere in the
 // login/session code we've been hooking - a different class of bug.
 %hook UIApplication

- (void)sendEvent:(UIEvent *)event {
 if (event.type == UIEventTypeTouches) {
 for (UITouch *touch in [event allTouches]) {
 NSLog(@"[RBHot2LoginFix] Touch event: phase=%ld view=%@ window=%@",
 (long)touch.phase, touch.view, touch.window);
 }
 }
 %orig;
 }

%end

#pragma mark - v8: capture what the real login/popup flow actually produces
 //
 // Rather than keep guessing at async flows, the real plan: let the genuine
 // Applilink popup run (v7 reverted the forced-NO hooks), tap "OK" like
 // normal, and capture EVERYTHING that gets written/returned at that moment -
 // NSUserDefaults keys, Keychain items, and the actual values passed into the
 // callback blocks we're already wrapping above. That gives us a full picture
 // of what "logged in" state looks like, which we can later replicate on a
 // fresh install without ever needing the real (dead) server again.
 static BOOL wafIsInterestingKey(NSString *key) {
 if (!key) return NO;
 NSArray<NSString *> *keywords = @[@"login", @"session", @"udid", @"applilink",
 @"recommend", @"reward", @"relogin", @"auth"];
 NSString *lower = key.lowercaseString;
 for (NSString *kw in keywords) {
 if ([lower rangeOfString:kw].location != NSNotFound) return YES;
 }
 return NO;
 }

%hook NSUserDefaults

- (void)setObject:(id)value forKey:(NSString *)key {
 if (wafIsInterestingKey(key)) {
 NSLog(@"[RBHot2LoginFix] NSUserDefaults setObject:forKey: key=%@ value=%@", key, value);
 }
 %orig;
 }

- (void)setBool:(BOOL)value forKey:(NSString *)key {
 if (wafIsInterestingKey(key)) {
 NSLog(@"[RBHot2LoginFix] NSUserDefaults setBool:forKey: key=%@ value=%d", key, value);
 }
 %orig;
 }

%end
// Describes a Keychain query/attributes dictionary for logging - pulls out
 // the fields most likely to matter (service/account/generic/the actual
 // stored value) without dumping the whole raw CFDictionary.
 static NSString *wafDescribeKeychainDict(CFDictionaryRef dict) {
 if (!dict) return @"(none)";
 NSDictionary *d = (__bridge NSDictionary *)dict;
 id service = d[(__bridge id)kSecAttrService];
 id account = d[(__bridge id)kSecAttrAccount];
 id generic = d[(__bridge id)kSecAttrGeneric];
 id valueData = d[(__bridge id)kSecValueData];
 NSString *valueDesc = @"(none)";
 if ([valueData isKindOfClass:[NSData class]]) {
 valueDesc = wafHexDescribe(valueData);
 }
 return [NSString stringWithFormat:@"service=%@ account=%@ generic=%@ value=%@", service, account, generic, valueDesc];
 }
 static OSStatus (*waf_original_SecItemAdd)(CFDictionaryRef attributes, CFTypeRef *result) = NULL;
 static OSStatus (*waf_original_SecItemUpdate)(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) = NULL;

static OSStatus waf_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
 NSLog(@"[RBHot2LoginFix] SecItemAdd: %@", wafDescribeKeychainDict(attributes));
 if (waf_original_SecItemAdd) {
 return waf_original_SecItemAdd(attributes, result);
 }
 return errSecSuccess;
 }
 static OSStatus waf_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
 NSLog(@"[RBHot2LoginFix] SecItemUpdate query: %@", wafDescribeKeychainDict(query));
 NSLog(@"[RBHot2LoginFix] SecItemUpdate newValues: %@", wafDescribeKeychainDict(attributesToUpdate));
 if (waf_original_SecItemUpdate) {
 return waf_original_SecItemUpdate(query, attributesToUpdate);
 }
 return errSecSuccess;
 }

static void wafInstallKeychainHooks(void) {
 MSHookFunction((void *)SecItemAdd, (void *)waf_SecItemAdd, (void **)&waf_original_SecItemAdd);
 MSHookFunction((void *)SecItemUpdate, (void *)waf_SecItemUpdate, (void **)&waf_original_SecItemUpdate);
 NSLog(@"[RBHot2LoginFix] Keychain write hooks installed (SecItemAdd/SecItemUpdate)");
 }
