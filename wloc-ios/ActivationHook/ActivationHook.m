//
//  ActivationHook.m
//  1.1.2 注入式授权门禁 dylib
//
//  只加一层 UI 遮挡门禁，不修改 wloc 的定位/配对/隧道任何逻辑。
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
static NSString *const kUUIDKey   = @"dev.reloc.device.uuid";
static NSString *const kRecordKey = @"dev.reloc.activation.v4";
static NSString *const kLegacyKey = @"dev.reloc.activation.v3";

#pragma mark - Keychain

static NSString *AHKeychainRead(NSString *key) {
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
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
        (__bridge id)kSecAttrAccount: key
    };
    NSMutableDictionary *add = [base mutableCopy];
    add[(__bridge id)kSecValueData] = data;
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
    CCHmac(kCCHmacAlgorithmCCHmacSHA256, kSecret, sizeof(kSecret),
           [message UTF8String], strlen([message UTF8String]), mac);
    return [NSData dataWithBytes:mac length:CC_SHA256_DIGEST_LENGTH];
}

#pragma mark - 设备码

static NSString *AHStableUUID(void) {
    NSString *saved = AHKeychainRead(kUUIDKey);
    if (saved.length > 0) return saved;
    NSString *fresh = [NSUUID UUID].UUIDString;
    AHKeychainSave(fresh, kUUIDKey);
    return fresh;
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
    // 校验日期合法性：格式化回去必须一致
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

static BOOL AHIsActivated(void) {
    NSString *device = AHDeviceCode();
    NSString *raw = AHKeychainRead(kRecordKey);
    if (raw.length == 0) {
        // 迁移旧版 UserDefaults 永久授权
        NSString *legacy = [[NSUserDefaults standardUserDefaults] stringForKey:kLegacyKey];
        if ([legacy isEqualToString:device]) {
            AHKeychainSave([NSString stringWithFormat:@"%@|PERMANENT", device], kRecordKey);
            return YES;
        }
        return NO;
    }
    NSArray *parts = [raw componentsSeparatedByString:@"|"];
    if (parts.count != 2 || ![parts[0] isEqualToString:device]) return NO;
    NSString *token = parts[1];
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
    // 白名单过滤：只保留字母/数字/连字符，兼容粘贴换行与零宽字符
    NSMutableString *clean = [NSMutableString string];
    for (NSUInteger i = 0; i < input.length; i++) {
        unichar ch = [[input uppercaseString] characterAtIndex:i];
        if (ch == '-' || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')) {
            [clean appendFormat:@"%C", ch];
        }
    }
    NSString *code = clean;
    NSString *device = AHDeviceCode();

    int day = AHParseTimed(code, device);
    if (day > 0) {
        AHKeychainSave([NSString stringWithFormat:@"%@|%d", device, day], kRecordKey);
        return YES;
    }
    if (AHVerifyPermanent(code, device)) {
        AHKeychainSave([NSString stringWithFormat:@"%@|PERMANENT", device], kRecordKey);
        return YES;
    }
    return NO;
}

#pragma mark - 门禁 UI

@interface AHGate : NSObject <UITextFieldDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) UITextField *input;
@property (nonatomic, strong) UILabel *hint;
@property (nonatomic, strong) NSString *deviceCode;
+ (instancetype)shared;
@end

@implementation AHGate

+ (instancetype)shared {
    static AHGate *g = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ g = [[AHGate alloc] init]; });
    return g;
}

- (void)show {
    if (self.window) return;
    self.deviceCode = AHDeviceCode();

    UIWindow *w = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    w.windowLevel = UIWindowLevelAlert + 100; // 盖住主界面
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

    // 复制设备码按钮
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
            weak.window.hidden = YES;
            weak.window = nil;
        });
    } else {
        self.hint.textColor = [UIColor systemRedColor];
        self.hint.text = @"激活码无效或已过期，请检查后重试";
    }
}

@end

#pragma mark - 启动挂钩

static void AHInstall(void) {
    // 已激活则不显示门禁
    if (AHIsActivated()) return;

    // 监听 App 启动完成通知（不依赖任何被剥离的 Swift 符号）
    __block id observer = [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidFinishLaunchingNotification
                    object:nil queue:[NSOperationQueue mainQueue]
               usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (!AHIsActivated()) [[AHGate shared] show];
            });
            [[NSNotificationCenter defaultCenter] removeObserver:observer];
        }];
}

__attribute__((constructor)) static void ah_init(void) {
    @autoreleasepool {
        AHInstall();
    }
}
