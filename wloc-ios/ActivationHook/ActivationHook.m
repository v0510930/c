//
//  ActivationHook.m  —  v2
//  wloc 1.1.2 / 1.2.1 注入式授权门禁 dylib
//
//  v2 修复「门禁不显示、可直接进入」：
//   1) UIWindow 必须关联 foreground active 的 UIWindowScene（SwiftUI/Scene 生命周期下
//      initWithFrame: 创建的 window 不会渲染）
//   2) 多通知 + 多次延迟 + watchdog 反复置顶，防止 App 自己的 window 后建盖住门禁
//   3) Keychain 查询加 kSecAttrService，避免跨 App 误读「已激活」记录
//   4) +load 与 constructor 双保险（dispatch_once 防重复）
//
//  v3 修复「设备码每次变 / 30天5天失效」（与限期版 v1.0.7 修复版同步）：
//   5) 设备码种子改为多级稳定：Keychain(seed.v2) > 迁移旧 uuid > IDFV > 随机兜底，
//      解决随机 UUID 条目丢失导致设备码漂移
//   6) 授权记录改为 "到期日|签发设备码"，有效性只看到期日、不再强比较设备码，
//      设备码漂移不再让已激活授权静默失效；旧 v4/v3 记录自动迁移到 v5
//
//  只加一层 UI 遮挡门禁，不修改 wloc 的定位/配对/隧道任何逻辑。
//  设备码派生算法（SHA256 -> Base32 前15字节 -> 分组）与密钥完全不变，
//  算法与 keygen.py / KeygenEngine.swift / ActivationManager.swift 完全一致。
//
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonCrypto.h>
#include <objc/runtime.h>
#include <string.h>

#pragma mark - 配置（与注册机一致）

static const unsigned char kSecret[32] = {
    242, 69, 248, 169, 96, 183, 99, 119, 100, 52, 230, 200, 163, 206, 157, 183,
    100, 110, 143, 254, 155, 242, 196, 63, 143, 212, 91, 125, 9, 185, 254, 143
};
static NSString *const kService    = @"dev.reloc.activation.hook";
static NSString *const kSeedKey    = @"dev.reloc.device.seed.v2";   // v3 新增：稳定种子
static NSString *const kUUIDKey    = @"dev.reloc.device.uuid";      // 旧版随机 UUID（迁移用）
static NSString *const kRecordKey  = @"dev.reloc.activation.v5";    // v3 新增：到期日|签发设备码
static NSString *const kRecordV4   = @"dev.reloc.activation.v4";    // 旧版：设备码|到期日
static NSString *const kLegacyKey  = @"dev.reloc.activation.v3";

#pragma mark - Keychain（加 service 隔离，避免读到其他 App 的激活记录）

static NSString *AHKeychainRead(NSString *key) {
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kService,
        (__bridge id)kSecAttrAccount: key,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    };
    CFTypeRef item = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &item) == errSecSuccess && item) {
        NSData *d = (__bridge_transfer NSData *)item;
        return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    }
    return nil;
}

static BOOL AHKeychainSave(NSString *value, NSString *key) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *base = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kService,
        (__bridge id)kSecAttrAccount: key
    };
    NSMutableDictionary *add = [base mutableCopy];
    add[(__bridge id)kSecValueData] = data;
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
    OSStatus st = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    if (st == errSecDuplicateItem) {
        st = SecItemUpdate((__bridge CFDictionaryRef)base,
                           (__bridge CFDictionaryRef)@{ (__bridge id)kSecValueData: data });
    }
    return st == errSecSuccess;
}

static void AHKeychainRemove(NSString *key) {
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kService,
        (__bridge id)kSecAttrAccount: key
    };
    SecItemDelete((__bridge CFDictionaryRef)q);
}

#pragma mark - Base32 (RFC4648, A-Z2-7, no padding)

static NSString *const kAlphabet = @"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

static NSString *AHBase32Encode(const unsigned char *data, size_t len) {
    NSMutableString *out = [NSMutableString string];
    int bits = 0, value = 0;
    for (size_t i = 0; i < len; i++) {
        value = (value << 8) | data[i];
        bits += 8;
        while (bits >= 5) {
            [out appendFormat:@"%C", [kAlphabet characterAtIndex:(value >> (bits - 5)) & 31]];
            bits -= 5;
        }
    }
    if (bits > 0) {
        [out appendFormat:@"%C", [kAlphabet characterAtIndex:(value << (5 - bits)) & 31]];
    }
    return out;
}

static NSData *AHBase32Decode(NSString *s) {
    int bits = 0, buffer = 0;
    NSMutableData *out = [NSMutableData data];
    s = [s uppercaseString];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar ch = [s characterAtIndex:i];
        NSRange r = [kAlphabet rangeOfString:[NSString stringWithCharacters:&ch length:1]];
        if (r.location == NSNotFound) return nil;
        buffer = (buffer << 5) | (int)r.location;
        bits += 5;
        if (bits >= 8) {
            unsigned char byte = (unsigned char)((buffer >> (bits - 8)) & 0xff);
            [out appendBytes:&byte length:1];
            bits -= 8;
        }
    }
    return out;
}

#pragma mark - HMAC-SHA256 (CommonCrypto，字节结果与纯 Swift 实现一致)

static NSData *AHMac(NSString *message) {
    unsigned char mac[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, kSecret, sizeof(kSecret),
           [message UTF8String], strlen([message UTF8String]), mac);
    return [NSData dataWithBytes:mac length:CC_SHA256_DIGEST_LENGTH];
}

#pragma mark - 设备码

// v3：稳定种子，按可靠性从高到低取值。
// 关键：种子本身要稳定，否则设备码（SHA256(种子)）跟着漂移，旧授权就失配。
static NSString *AHStableUUID(void) {
    // 1) 新版 Keychain（service 隔离 + AfterFirstUnlock，跨重装/重签保留）
    NSString *saved = AHKeychainRead(kSeedKey);
    if (saved.length > 0) return saved;
    // 2) 迁移旧版随机 UUID 条目：保住已激活用户原来的设备码
    NSString *old = AHKeychainRead(kUUIDKey);
    if (old.length > 0) {
        AHKeychainSave(old, kSeedKey);
        return old;
    }
    // 3) identifierForVendor：同设备 + 同签名身份稳定，删除重装不变
    NSString *seed = nil;
    if ([UIDevice class]) {
        NSUUID *vendor = [[UIDevice currentDevice] identifierForVendor];
        if (vendor.UUIDString.length > 0) seed = [@"I" stringByAppendingString:vendor.UUIDString];
    }
    // 4) 极端兜底：随机 UUID（仅在系统不提供 IDFV 时使用）
    if (seed.length == 0) seed = [@"R" stringByAppendingString:[NSUUID UUID].UUIDString];
    AHKeychainSave(seed, kSeedKey);
    return seed;
}

static NSString *AHDeviceCode(void) {
    NSString *uuid = AHStableUUID();
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256([uuid UTF8String], (CC_LONG)strlen([uuid UTF8String]), digest);
    NSString *raw = AHBase32Encode(digest, 15); // 15 bytes -> 24 chars
    NSMutableArray *parts = [NSMutableArray array];
    for (int i = 0; i < raw.length; i += 6) {
        NSUInteger len = MIN((NSUInteger)6, raw.length - i);
        [parts addObject:[raw substringWithRange:NSMakeRange(i, len)]];
    }
    return [@"RLC-" stringByAppendingString:[parts componentsJoinedByString:@"-"]];
}

#pragma mark - 激活码校验

static NSData *AHMacPrefix(NSData *full, int count) {
    return [full subdataWithRange:NSMakeRange(0, MIN((NSUInteger)count, full.length))];
}

static BOOL AHVerifyPermanent(NSString *code, NSString *device) {
    NSData *provided = AHBase32Decode(code);
    if (!provided || provided.length != 16) return NO;
    NSData *mac = AHMac(device);
    return [AHMacPrefix(mac, 16) isEqualToData:provided];
}

// 返回到期日 YYYYMMDD（整数），无效返回 0
static int AHParseTimed(NSString *code, NSString *device) {
    NSArray *parts = [code componentsSeparatedByString:@"-"];
    if (parts.count != 3 || ![parts[0] isEqualToString:@"RLC2"]) return 0;
    NSString *dayStr = parts[1];
    if (dayStr.length != 8) return 0;
    int day = [dayStr intValue];
    if (day < 20000101 || day > 20991231) return 0;

    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"yyyyMMdd";
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    NSDate *expiry = [f dateFromString:dayStr];
    if (!expiry) return 0;
    if (![[f stringFromDate:expiry] isEqualToString:dayStr]) return 0;
    NSDate *today = [f dateFromString:[f stringFromDate:[NSDate date]]];
    if ([expiry compare:today] == NSOrderedAscending) return 0;

    NSData *provided = AHBase32Decode(parts[2]);
    if (!provided || provided.length != 16) return 0;
    NSString *payload = [NSString stringWithFormat:@"%@|%@", device, dayStr];
    NSData *mac = AHMac(payload);
    return [AHMacPrefix(mac, 16) isEqualToData:provided] ? day : 0;
}

#pragma mark - 授权状态

// v3：授权记录解耦。
// 新格式 v5: "到期日|签发设备码" —— 有效性只看到期日，不再强比较当前设备码；
// 设备码漂移时旧授权继续有效（旧版正是因 parts[0]!=device 而静默失效）。
// 同时兼容迁移旧 v4("设备码|到期日") 与 v3(UserDefaults 永久授权)。
static BOOL AHIsActivated(void) {
    NSString *token = nil;

    NSString *raw = AHKeychainRead(kRecordKey);
    if (raw.length > 0) {
        NSArray *parts = [raw componentsSeparatedByString:@"|"];
        if (parts.count == 2) {
            token = parts[0];              // 新格式：第一段是到期日
        } else {
            token = raw;                   // 容错：单段当到期日
        }
    } else {
        // 迁移旧 v4：设备码|到期日 -> 取第二段
        NSString *old = AHKeychainRead(kRecordV4);
        if (old.length > 0) {
            NSArray *op = [old componentsSeparatedByString:@"|"];
            if (op.count == 2) {
                token = op[1];
                AHKeychainSave([NSString stringWithFormat:@"%@|%@", token, op[0]], kRecordKey);
            }
        }
        // 迁移旧 v3：永久授权（存的是设备码字符串）
        if (token.length == 0) {
            NSString *legacy = [[NSUserDefaults standardUserDefaults] stringForKey:kLegacyKey];
            if (legacy.length > 0) {
                token = @"PERMANENT";
                AHKeychainSave([NSString stringWithFormat:@"PERMANENT|%@", legacy], kRecordKey);
            }
        }
    }

    if (token.length == 0) return NO;
    if ([token isEqualToString:@"PERMANENT"]) return YES;

    int day = [token intValue];
    if (day == 0) return NO;
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"yyyyMMdd";
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    NSDate *expiry = [f dateFromString:token];
    NSDate *today = [f dateFromString:[f stringFromDate:[NSDate date]]];
    if (!expiry || [expiry compare:today] == NSOrderedAscending) {
        AHKeychainRemove(kRecordKey);
        return NO;
    }
    return YES;
}

static BOOL AHActivate(NSString *input) {
    NSMutableString *clean = [NSMutableString string];
    NSString *up = [input uppercaseString];
    for (NSUInteger i = 0; i < up.length; i++) {
        unichar ch = [up characterAtIndex:i];
        if (ch == '-' || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')) {
            [clean appendFormat:@"%C", ch];
        }
    }
    NSString *code = clean;
    NSString *device = AHDeviceCode();

    int day = AHParseTimed(code, device);
    if (day > 0) {
        // v3 新格式：到期日在前，签发设备码在后（仅记录，不参与有效性判定）
        AHKeychainSave([NSString stringWithFormat:@"%d|%@", day, device], kRecordKey);
        return YES;
    }
    if (AHVerifyPermanent(code, device)) {
        AHKeychainSave([NSString stringWithFormat:@"PERMANENT|%@", device], kRecordKey);
        return YES;
    }
    return NO;
}

#pragma mark - 前台 UIWindowScene

static UIWindowScene *AHForegroundScene(void) {
    if (![UIApplication class]) return nil;
    UIApplication *app = [UIApplication sharedApplication];
    if (![app respondsToSelector:@selector(connectedScenes)]) return nil;
    UIWindowScene *fallback = nil;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (!fallback) fallback = ws;
        if (ws.activationState == UISceneActivationStateForegroundActive) return ws;
    }
    return fallback;
}

#pragma mark - 门禁 UI

@interface AHGate : NSObject <UITextFieldDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) UITextField *input;
@property (nonatomic, strong) UILabel *hint;
@property (nonatomic, strong) NSString *deviceCode;
@property (nonatomic, strong) NSTimer *watchdog;
+ (instancetype)shared;
- (void)show;
- (void)bringToFront;
- (void)dismiss;
@end

@implementation AHGate

+ (instancetype)shared {
    static AHGate *g = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ g = [[AHGate alloc] init]; });
    return g;
}

- (void)show {
    if (![NSThread isMainThread]) {
        __weak typeof(self) weak = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weak show]; });
        return;
    }
    if (self.window) { [self bringToFront]; return; }

    self.deviceCode = AHDeviceCode();

    // 关键：必须关联 windowScene，否则 scene 生命周期下 window 不会被渲染
    UIWindowScene *scene = AHForegroundScene();
    UIWindow *w = nil;
    if (scene) w = [[UIWindow alloc] initWithWindowScene:scene];
    if (!w) w = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    w.frame = [UIScreen mainScreen].bounds;
    w.windowLevel = UIWindowLevelAlert + 1000;
    w.backgroundColor = [UIColor systemBackgroundColor];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:w.bounds];
    [w addSubview:scroll];

    CGFloat width = MIN(w.bounds.size.width - 48, 400);
    CGFloat x = (w.bounds.size.width - width) / 2;
    CGFloat y = 90;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(x, y, width, 40)];
    title.text = @"怪咖定位";
    title.font = [UIFont boldSystemFontOfSize:28];
    title.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:title]; y += 55;

    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(x, y, width, 30)];
    sub.text = @"设备授权";
    sub.font = [UIFont systemFontOfSize:17];
    sub.textAlignment = NSTextAlignmentCenter;
    sub.textColor = [UIColor secondaryLabelColor];
    [scroll addSubview:sub]; y += 50;

    UILabel *devTitle = [[UILabel alloc] initWithFrame:CGRectMake(x, y, width, 22)];
    devTitle.text = @"本机设备码（发给管理员换取激活码）";
    devTitle.font = [UIFont systemFontOfSize:13];
    devTitle.textColor = [UIColor secondaryLabelColor];
    [scroll addSubview:devTitle]; y += 28;

    UILabel *dev = [[UILabel alloc] initWithFrame:CGRectMake(x, y, width, 60)];
    dev.text = self.deviceCode;
    dev.font = [UIFont fontWithName:@"Menlo" size:16];
    dev.textAlignment = NSTextAlignmentCenter;
    dev.numberOfLines = 2;
    dev.lineBreakMode = NSLineBreakByCharWrapping;
    dev.backgroundColor = [UIColor secondarySystemBackgroundColor];
    dev.layer.cornerRadius = 10;
    dev.clipsToBounds = YES;
    [scroll addSubview:dev]; y += 78;

    UIButton *copy = [UIButton buttonWithType:UIButtonTypeSystem];
    copy.frame = CGRectMake(x, y, width, 40);
    [copy setTitle:@"复制设备码" forState:UIControlStateNormal];
    [copy addTarget:self action:@selector(copyDevice) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:copy]; y += 55;

    UITextField *input = [[UITextField alloc] initWithFrame:CGRectMake(x, y, width, 48)];
    input.borderStyle = UITextBorderStyleRoundedRect;
    input.placeholder = @"粘贴激活码";
    input.font = [UIFont systemFontOfSize:15];
    input.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    input.autocorrectionType = UITextAutocorrectionTypeNo;
    input.spellCheckingType = UITextSpellCheckingTypeNo;
    input.delegate = self;
    self.input = input;
    [scroll addSubview:input]; y += 62;

    UIButton *go = [UIButton buttonWithType:UIButtonTypeSystem];
    go.frame = CGRectMake(x, y, width, 48);
    [go setTitle:@"激活" forState:UIControlStateNormal];
    go.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    go.backgroundColor = [UIColor systemBlueColor];
    [go setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    go.layer.cornerRadius = 10;
    [go addTarget:self action:@selector(activateTap) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:go]; y += 62;

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(x, y, width, 44)];
    hint.text = @"";
    hint.font = [UIFont systemFontOfSize:13];
    hint.textColor = [UIColor systemRedColor];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.numberOfLines = 2;
    self.hint = hint;
    [scroll addSubview:hint]; y += 50;

    UILabel *author = [[UILabel alloc] initWithFrame:CGRectMake(x, y, width, 30)];
    author.text = @"洛巴牛  微信：v0510930";
    author.font = [UIFont systemFontOfSize:13];
    author.textColor = [UIColor tertiaryLabelColor];
    author.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:author]; y += 40;

    scroll.contentSize = CGSizeMake(w.bounds.size.width, y + 30);

    self.window = w;
    [w makeKeyAndVisible];
    [self startWatchdog];
}

- (void)startWatchdog {
    if (self.watchdog) return;
    self.watchdog = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                     target:self
                                                   selector:@selector(tick)
                                                   userInfo:nil
                                                    repeats:YES];
}

- (void)tick {
    if (AHIsActivated()) { [self dismiss]; return; }
    [self bringToFront];
}

// 反复置顶：若 window 建立时还没有 scene（早期回调），一旦 scene 就绪就重建
- (void)bringToFront {
    if (!self.window) { [self show]; return; }
    UIWindowScene *scene = AHForegroundScene();
    if (scene && self.window.windowScene == nil) {
        [self dismiss];
        [self show];
        return;
    }
    self.window.hidden = NO;
    self.window.windowLevel = UIWindowLevelAlert + 1000;
    [self.window makeKeyAndVisible];
}

- (void)dismiss {
    [self.watchdog invalidate];
    self.watchdog = nil;
    self.window.hidden = YES;
    self.window = nil;
}

- (void)copyDevice {
    [UIPasteboard generalPasteboard].string = self.deviceCode;
    self.hint.textColor = [UIColor systemGreenColor];
    self.hint.text = @"设备码已复制";
}

- (void)activateTap {
    [self.input resignFirstResponder];
    if (AHActivate(self.input.text ?: @"")) {
        self.hint.textColor = [UIColor systemGreenColor];
        self.hint.text = @"激活成功，正在进入…";
        __weak typeof(self) weak = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weak dismiss];
        });
    } else {
        self.hint.textColor = [UIColor systemRedColor];
        self.hint.text = @"激活码无效或已过期，请检查后重试";
    }
}

@end

#pragma mark - 启动挂钩

static void AHEnsureGate(void) {
    if (AHIsActivated()) return;
    if ([NSThread isMainThread]) {
        [[AHGate shared] show];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!AHIsActivated()) [[AHGate shared] show];
        });
    }
}

static void AHInstallOnce(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        NSOperationQueue *mq = [NSOperationQueue mainQueue];

        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil queue:mq
                   usingBlock:^(NSNotification *n) { AHEnsureGate(); }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil queue:mq
                   usingBlock:^(NSNotification *n) { AHEnsureGate(); }];
        [nc addObserverForName:UISceneDidActivateNotification
                        object:nil queue:mq
                   usingBlock:^(NSNotification *n) { AHEnsureGate(); }];

        // 多次延迟兜底：scene/window 可能晚于启动通知才创建
        for (NSNumber *d in @[@0.2, @0.6, @1.5, @3.0, @6.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)([d doubleValue] * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ AHEnsureGate(); });
        }
    });
}

@interface AHBootstrap : NSObject
@end
@implementation AHBootstrap
+ (void)load {
    @autoreleasepool { AHInstallOnce(); }
}
@end

__attribute__((constructor)) static void ah_init(void) {
    @autoreleasepool { AHInstallOnce(); }
}
