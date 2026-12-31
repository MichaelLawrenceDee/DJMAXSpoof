#import <Foundation/Foundation.h>
 #import <objc/runtime.h>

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

 wafScanForLoginMethods(@"ctor/immediate");

 // Re-scan a couple more times in case the login/session manager class is
 // registered later during app startup rather than at dylib load time.
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
 wafScanForLoginMethods(@"+2s");
 });
dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
 wafScanForLoginMethods(@"+6s");
 });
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
