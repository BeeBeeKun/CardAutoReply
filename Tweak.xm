// ============================================================================
//  CardAutoReply  —  抖音私信「自动回复卡片」模块
//  ---------------------------------------------------------------------------
//  设计：
//    * 收到对方私信 -> 关键词匹配 -> 命中则回一张卡片；未命中走「默认卡片」
//    * 卡片内容可配多条规则（关键词 / 封面URL / 标题 / 描述 / 跳转链接）
//    * 每个会话冷却 N 分钟，避免刷屏 / 触发风控
//    * 卡片发送全部走抖音原生类，零第三方 dylib 依赖
// ============================================================================

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "CardAutoReply.h"

#pragma mark - 抖音原生类声明

@interface IESIMSendMessageModel : NSObject
- (id)initWithConversationId:(id)a0;
@property (nonatomic) long long messageType;
@property (copy, nonatomic) NSDictionary *messageContentDict;
@end

@interface IESIMMessageSender : NSObject
- (void)asyncSendMessage:(id)a0 completion:(void (^)(id result))a1;
- (id)sendMessage:(id)a0;
@end

@interface AWEIMMessageConversation : NSObject
@property (copy, nonatomic) NSString *conversationID;
@property (nonatomic) id con;
@end

@interface AWEIMMessageListViewModel : NSObject
@property (retain, nonatomic) AWEIMMessageConversation *conversation;
@end

@interface AWEIMMessageListDataComponent : NSObject
@property (retain, nonatomic) AWEIMMessageListViewModel *listViewModel;
@end

@interface AWEIMChatViewController : UIViewController
@property (copy, nonatomic) NSString *conversationID;
@end

#pragma mark - 会话跟踪

static NSString *gAHRActiveConversationID = nil;

NSString *AHRGetActiveConversationID(void) {
    return gAHRActiveConversationID;
}

void AHRSetActiveConversationID(NSString *cid) {
    if (cid && [cid isKindOfClass:[NSString class]] && cid.length > 0) {
        gAHRActiveConversationID = [cid copy];
    }
}

#pragma mark - 配置存储实现

@implementation AHRStore

+ (NSUserDefaults *)ud { return [NSUserDefaults standardUserDefaults]; }

+ (BOOL)enabled { return [[self ud] boolForKey:kAHREnabled]; }
+ (void)setEnabled:(BOOL)e { [[self ud] setBool:e forKey:kAHREnabled]; [[self ud] synchronize]; }

+ (NSInteger)cooldownMinutes {
    id v = [[self ud] objectForKey:kAHRCooldownMin];
    return v ? MAX(0, [v integerValue]) : 5;
}
+ (void)setCooldownMinutes:(NSInteger)m {
    [[self ud] setInteger:MAX(0, m) forKey:kAHRCooldownMin]; [[self ud] synchronize];
}

+ (NSMutableArray<NSMutableDictionary *> *)rules {
    NSArray *raw = [[self ud] arrayForKey:kAHRDefaults];
    NSMutableArray *out = [NSMutableArray array];
    for (id d in raw) {
        if ([d isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *m = [d mutableCopy];
            if (!m[kR_shell]) m[kR_shell] = kAHRShellDuoshan;
            [out addObject:m];
        }
    }
    return out;
}
+ (void)saveRules:(NSArray *)rules {
    [[self ud] setObject:(rules ?: @[]) forKey:kAHRDefaults];
    [[self ud] synchronize];
}

+ (NSMutableArray<NSMutableDictionary *> *)miniAppRules {
    id rawObj = [[self ud] objectForKey:kAHRMiniAppRules];
    if (!rawObj) {
        // 首次使用预置默认测试规则「xu」
        NSMutableDictionary *seed = [@{
            kMR_name:    @"xu",
            kMR_link:    @"https://tcnetm1i7wl2.doubaoapps.com/app/app_17jg3n877pn/con?alias=xu",
            kMR_title:   @"点击咨询",
            kMR_cover:   @"",
            kMR_appId:   @"ttdffea94340c22af901",
            kMR_appName: @"成长伙伴"
        } mutableCopy];
        [[self ud] setObject:@[seed] forKey:kAHRMiniAppRules];
        [[self ud] synchronize];
        return [NSMutableArray arrayWithObject:seed];
    }
    NSArray *raw = [rawObj isKindOfClass:[NSArray class]] ? (NSArray *)rawObj : @[];
    NSMutableArray *out = [NSMutableArray array];
    for (id d in raw) {
        if ([d isKindOfClass:[NSDictionary class]]) {
            [out addObject:[d mutableCopy]];
        }
    }
    return out;
}

+ (void)saveMiniAppRules:(NSArray *)rules {
    [[self ud] setObject:(rules ?: @[]) forKey:kAHRMiniAppRules];
    [[self ud] synchronize];
}

+ (NSArray<NSString *> *)splitKeywords:(NSString *)kw {
    static NSCharacterSet *seps = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        seps = [NSCharacterSet characterSetWithCharactersInString:@"，,、;；| /\t\n\r"];
    });
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *piece in [kw componentsSeparatedByCharactersInSet:seps]) {
        NSString *w = [piece stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (w.length) [out addObject:w];
    }
    return out;
}

+ (NSDictionary *)matchRuleForText:(NSString *)text {
    NSString *t = text ?: @"";
    NSString *tt = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSDictionary *fallback = nil;
    for (NSDictionary *r in [self rules]) {
        NSString *kw = [r[kR_keyword] isKindOfClass:[NSString class]] ? r[kR_keyword] : @"";
        NSArray<NSString *> *words = [self splitKeywords:kw];
        if (words.count == 0) {
            if (!fallback) fallback = r;          // 默认兜底卡片（关键词为空）
            continue;
        }
        BOOL exact = [r[kR_exact] boolValue];
        BOOL hit = NO;
        for (NSString *w in words) {
            if (exact) {
                hit = ([tt caseInsensitiveCompare:w] == NSOrderedSame);
            } else {
                hit = ([t rangeOfString:w options:NSCaseInsensitiveSearch].location != NSNotFound);
            }
            if (hit) break;
        }
        if (hit) return r;
    }
    return fallback;
}

+ (BOOL)canSendForConversation:(NSString *)convID {
    if (convID.length == 0) return NO;
    NSInteger cd = [self cooldownMinutes];
    if (cd <= 0) return YES;
    NSDictionary *map = [[self ud] dictionaryForKey:kAHRLastSend];
    id last = map[convID];
    if (!last) return YES;
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSince1970] - [last doubleValue];
    return elapsed >= cd * 60.0;
}

+ (void)markSentForConversation:(NSString *)convID {
    if (convID.length == 0) return;
    NSMutableDictionary *map = [([[self ud] dictionaryForKey:kAHRLastSend] ?: @{}) mutableCopy];
    map[convID] = @([[NSDate date] timeIntervalSince1970]);
    [[self ud] setObject:map forKey:kAHRLastSend];
    [[self ud] synchronize];
}

@end

#pragma mark - 消息解析

static long long AHRCurrentUID(id notifier) {
    static long long cached = 0;
    if (cached != 0) return cached;
    @try {
        id r = nil;
        @try { r = [notifier valueForKey:@"_r"]; } @catch (__unused NSException *e) {}
        NSArray *targets = r ? @[r] : @[];
        for (id t in targets) {
            for (NSString *ck in @[ @"currentUserID" ]) {
                SEL s = NSSelectorFromString(ck);
                if ([t respondsToSelector:s]) {
                    long long v = ((long long(*)(id, SEL))objc_msgSend)(t, s);
                    if (v != 0) { cached = v; return cached; }
                }
            }
            for (NSString *ck in @[ @"client", @"imClient", @"IMClient" ]) {
                SEL s = NSSelectorFromString(ck);
                if ([t respondsToSelector:s]) {
                    id c = ((id(*)(id, SEL))objc_msgSend)(t, s);
                    if ([c respondsToSelector:@selector(currentUserID)]) {
                        long long v = ((long long(*)(id, SEL))objc_msgSend)(c, @selector(currentUserID));
                        if (v != 0) { cached = v; return cached; }
                    }
                }
            }
        }
    } @catch (__unused NSException *e) {}
    return cached;
}

// 兼容解析各类 TIMX 消息文本格式（字典、JSON字符串、纯文本等）
static NSString *AHRTIMXText(id msg) {
    if (!msg) return nil;
    NSString *result = nil;
    @try {
        id c = nil;
        if ([msg respondsToSelector:@selector(content)]) {
            c = ((id(*)(id, SEL))objc_msgSend)(msg, @selector(content));
        }

        if ([c isKindOfClass:[NSDictionary class]]) {
            NSDictionary *d = (NSDictionary *)c;
            id t = d[@"text"] ?: d[@"content"] ?: d[@"aweme_text"] ?: d[@"message"];
            if ([t isKindOfClass:[NSString class]]) result = t;
            if (!result.length) {
                for (id v in d.allValues) {
                    if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) {
                        result = v;
                        break;
                    }
                }
            }
        } else if ([c isKindOfClass:[NSString class]]) {
            NSString *str = (NSString *)c;
            if ([str hasPrefix:@"{"] && [str hasSuffix:@"}"]) {
                NSData *jsonData = [str dataUsingEncoding:NSUTF8StringEncoding];
                if (jsonData) {
                    id obj = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
                    if ([obj isKindOfClass:[NSDictionary class]]) {
                        NSDictionary *d = (NSDictionary *)obj;
                        id t = d[@"text"] ?: d[@"content"] ?: d[@"aweme_text"] ?: d[@"message"];
                        if ([t isKindOfClass:[NSString class]]) result = t;
                    }
                }
            }
            if (!result.length) result = str;
        } else if ([c isKindOfClass:[NSData class]]) {
            id obj = [NSJSONSerialization JSONObjectWithData:(NSData *)c options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                NSDictionary *d = (NSDictionary *)obj;
                id t = d[@"text"] ?: d[@"content"] ?: d[@"aweme_text"] ?: d[@"message"];
                if ([t isKindOfClass:[NSString class]]) result = t;
            }
        }

        // 兜底直接扫描对象常见属性
        if (!result.length) {
            for (NSString *selKey in @[ @"text", @"displayContent", @"hintContent", @"summary" ]) {
                SEL sel = NSSelectorFromString(selKey);
                if ([msg respondsToSelector:sel]) {
                    id val = ((id(*)(id, SEL))objc_msgSend)(msg, sel);
                    if ([val isKindOfClass:[NSString class]] && [(NSString *)val length]) {
                        result = val;
                        break;
                    }
                }
            }
        }
    } @catch (__unused NSException *e) {}

    result = [result stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return result.length ? result : nil;
}

static NSString *AHRPercentEncodeQueryValue(NSString *str) {
    if (!str || str.length == 0) return @"";
    NSMutableCharacterSet *set = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    [set removeCharactersInString:@":/?#[]@!$&'()*+,;="];
    return [str stringByAddingPercentEncodingWithAllowedCharacters:set] ?: str;
}

static NSString *AHRWrapAwemeWebViewURL(NSString *targetUrl) {
    if (!targetUrl || targetUrl.length == 0) return @"";
    if ([targetUrl hasPrefix:@"aweme://"]) return targetUrl;
    return [NSString stringWithFormat:@"aweme://webview/?url=%@&%%", AHRPercentEncodeQueryValue(targetUrl)];
}

static void AHRDispatchSendMessageModel(IESIMSendMessageModel *model, NSString *tag) {
    Class SenderCls = objc_getClass("IESIMMessageSender");
    if (!SenderCls) {
        NSLog(@"[CardAutoReply] ❌ 缺少 IESIMMessageSender，发送中止");
        return;
    }

    id sender = nil;
    if ([SenderCls respondsToSelector:@selector(sharedSender)]) {
        sender = [SenderCls performSelector:@selector(sharedSender)];
    } else if ([SenderCls respondsToSelector:@selector(defaultSender)]) {
        sender = [SenderCls performSelector:@selector(defaultSender)];
    } else if ([SenderCls respondsToSelector:@selector(sender)]) {
        sender = [SenderCls performSelector:@selector(sender)];
    }
    if (!sender) {
        sender = [[SenderCls alloc] init];
    }

    NSLog(@"[CardAutoReply] 🚀 准备发送【%@】: type=%lld aweType=%@",
          tag, (long long)model.messageType, model.messageContentDict[@"aweType"]);
    if ([sender respondsToSelector:@selector(asyncSendMessage:completion:)]) {
        [sender asyncSendMessage:model completion:^(id result){
            @try {
                if ([result isKindOfClass:[NSError class]])
                    NSLog(@"[CardAutoReply] ❌ [%@] 发送失败: %@", tag, result);
                else
                    NSLog(@"[CardAutoReply] ✅ [%@] 发送成功/回调 result=%@ (类:%@)", tag, result, [result class]);
            } @catch (__unused NSException *e) {}
        }];
    } else if ([sender respondsToSelector:@selector(sendMessage:)]) {
        [sender sendMessage:model];
        NSLog(@"[CardAutoReply] ✅ [%@] 已调用 sendMessage:(同步)", tag);
    } else {
        NSLog(@"[CardAutoReply] ❌ [%@] IESIMMessageSender 无可用发送方法", tag);
    }
}

#pragma mark - 发送卡片

void AHRSendCard(NSString *convId, NSDictionary *rule) {
    if (convId.length == 0 || !rule) {
        NSLog(@"[CardAutoReply] ❌ AHRSendCard 参数缺失: convId=%@ rule=%@", convId, rule);
        return;
    }

    Class ModelCls  = objc_getClass("IESIMSendMessageModel");
    Class SenderCls = objc_getClass("IESIMMessageSender");
    if (!ModelCls || !SenderCls) {
        NSLog(@"[CardAutoReply] ❌ 缺少 IESIMSendMessageModel/IESIMMessageSender，发送中止");
        return;
    }

    NSString *shell = rule[kR_shell] ?: kAHRShellDuoshan;
    NSString *cover = rule[kR_cover] ?: @"";
    NSString *title = rule[kR_title] ?: @"";
    NSString *desc  = rule[kR_desc]  ?: @"";
    NSString *link  = rule[kR_link]  ?: @"";

    // 默认高权重抖音官方 CDN 签名图片
    NSString *finalCover = cover.length ? cover : @"https://p11-sign.douyinpic.com/obj/tos-cn-i-k3u1fbpfcp/3a2f54a23b3e43daac12a0c0de8ae3d0?lk3s=9698d6d2&x-expires=1824796800&x-signature=4X8g1k0DQVjKkTd2thlNEqabvgo%3D&from=2526598866&s=im_2&se=false&sc=image&biz_tag=aweme_im";
    NSString *finalTitle = title.length ? title : @"点击领取资料";
    NSString *finalDesc  = desc.length ? desc : @"已认证";
    NSString *finalLink  = link.length ? link : @"https://www.douyin.com";

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @try {
            IESIMSendMessageModel *model = [[ModelCls alloc] initWithConversationId:convId];
            NSDictionary *contentDict = nil;

            if ([shell isEqualToString:kAHRShellQishui]) {
                // 1. 汽水音乐外壳 (Type 60, aweType 6001)
                model.messageType = 60;
                contentDict = @{
                    @"aweType": @(6001),
                    @"client_key": @"awqcjhzz0qmqvi7i",
                    @"desc": finalDesc,
                    @"icon": @{
                        @"url_list": @[ finalCover ]
                    },
                    @"is_card": @(NO),
                    @"open_url": finalLink,
                    @"package_name": @"com.luna.music",
                    @"push_detail": finalTitle,
                    @"source_icon": @{
                        @"url_list": @[ @"https://p3-sign.douyinpic.com/obj/douyin-open-platform/504007564a8107a01dbb85e6ca269092?lk3s=4ced739e&x-expires=1801839600&x-signature=B%2FzYDX5he8BqUuAM%2FpGDDGNISxA%3D&from=1290630046" ]
                    },
                    @"source_title": @"汽水音乐",
                    @"sub_type": @(1),
                    @"title": [NSString stringWithFormat:@"%@\n%@", finalTitle, finalDesc]
                };
            } else if ([shell isEqualToString:kAHRShellDoubao]) {
                // 2. 豆包外壳 (Type 60, aweType 6001)
                model.messageType = 60;
                contentDict = @{
                    @"aweType": @(6001),
                    @"client_key": @"aw730v27vx2bu2qw",
                    @"desc": finalDesc,
                    @"icon": @{
                        @"url_list": @[ finalCover ]
                    },
                    @"is_card": @(NO),
                    @"open_url": finalLink,
                    @"package_name": @"com.bot.doubao",
                    @"push_detail": finalTitle,
                    @"source_icon": @{
                        @"url_list": @[ @"https://p3-sign.douyinpic.com/obj/douyin-open-platform/504007564a8107a01dbb85e6ca269092?lk3s=4ced739e&x-expires=1801839600&x-signature=B%2FzYDX5he8BqUuAM%2FpGDDGNISxA%3D&from=1290630046" ]
                    },
                    @"source_title": @"豆包",
                    @"sub_type": @(1),
                    @"title": [NSString stringWithFormat:@"%@\n%@", finalTitle, finalDesc]
                };
            } else if ([shell isEqualToString:kAHRShellToutiao]) {
                // 3. 今日头条外壳 (Type 60, aweType 6001)
                model.messageType = 60;
                contentDict = @{
                    @"aweType": @(6001),
                    @"client_key": @"awikua6yvbqai0ht",
                    @"desc": finalDesc,
                    @"icon": @{
                        @"url_list": @[ finalCover ]
                    },
                    @"is_card": @(NO),
                    @"open_url": finalLink,
                    @"package_name": @"com.ss.iphone.article.News",
                    @"push_detail": finalTitle,
                    @"source_icon": @{
                        @"url_list": @[ @"https://p3-sign.douyinpic.com/obj/douyin-open-platform/504007564a8107a01dbb85e6ca269092?lk3s=4ced739e&x-expires=1801839600&x-signature=B%2FzYDX5he8BqUuAM%2FpGDDGNISxA%3D&from=1290630046" ]
                    },
                    @"source_title": @"今日头条",
                    @"type_desc": @"今日头条",
                    @"sub_type": @(1),
                    @"title": [NSString stringWithFormat:@"%@\n%@", finalTitle, finalDesc]
                };
            } else if ([shell isEqualToString:kAHRShellLink]) {
                // 4. 网页链接外壳 (Type 26, aweType 0)
                model.messageType = 26;
                contentDict = @{
                    @"aweType": @(0),
                    @"awe_type": @(0),
                    @"cover_url": finalCover,
                    @"desc": finalDesc,
                    @"disable_forward": @(NO),
                    @"ecom_share_track_params": @"",
                    @"effect_id": @"ecommerce_gift_animate_01",
                    @"hint": @"",
                    @"im_extra": @{
                        @"disable_recall": @(NO),
                        @"forbid_group_chat": @(NO),
                        @"forbid_multi_select": @(NO),
                        @"share_source": @(0)
                    },
                    @"is_card": @(NO),
                    @"link_url": finalLink,
                    @"push_detail": finalTitle,
                    @"title": finalTitle,
                    @"ui_extra": @{
                        @"bg_color_type": @(0)
                    }
                };
            } else {
                // 5. 多闪外壳 (默认, Type 26, aweType 2621, 100% 免拦截)
                model.messageType = 26;
                contentDict = @{
                    @"activity_slogan": @"",
                    @"aweType": @(2621),
                    @"awe_type": @(2621),
                    @"bg_url": @"",
                    @"big_pic_url": @"",
                    @"cover_url": finalCover,
                    @"desc": finalDesc,
                    @"disable_forward": @(NO),
                    @"ecom_share_track_params": @"",
                    @"effect_id": @"ecommerce_gift_animate_01",
                    @"hint": @"",
                    @"im_extra": @{
                        @"disable_recall": @(NO),
                        @"forbid_group_chat": @(NO),
                        @"forbid_multi_select": @(NO),
                        @"im_card_track_data_str": @"{\"card_source\":\"middle_driving_page\",\"is_maya_installed\":\"1\"}",
                        @"share_source": @(0)
                    },
                    @"is_card": @(NO),
                    @"link_url": AHRWrapAwemeWebViewURL(finalLink),
                    @"link_url_v2": @"",
                    @"link_url_v2_version": @"",
                    @"micro_app_info": @{},
                    @"msg_track": @"",
                    @"push_detail": @"[消息卡片]",
                    @"scene_type": @"",
                    @"share_id": @"",
                    @"small_icon_url": @"",
                    @"title": finalTitle,
                    @"ui_extra": @{
                        @"bg_color_type": @(0)
                    }
                };
            }

            model.messageContentDict = contentDict;
            AHRDispatchSendMessageModel(model, [NSString stringWithFormat:@"%@外壳:%@", shell, finalTitle]);
        } @catch (NSException *e) {
            NSLog(@"[CardAutoReply] ❌ 发送异常: %@", e);
        }
    });
}

#pragma mark - 发送小程序卡片 (Type 110, aweType 110144)

static NSString * const kAHRDefaultMiniAppID     = @"ttdffea94340c22af901";
static NSString * const kAHRDefaultMiniAppName   = @"成长伙伴";
static NSString * const kAHRDefaultMiniAppTitle  = @"点击咨询";
static NSString * const kAHRDefaultMiniAppIcon   = @"https://p3-developer-sign.bytemaimg.com/tos-cn-i-ke512zj2cu/400cf8321e514021aeb7db7122c98431~tplv-ke512zj2cu-jpg.jpeg?lk3s=9faec0cc&x-expires=2742128606&x-signature=ESKrhw9nHQcuvH9G66TWTCK1o14%3D";
static NSString * const kAHRDefaultMiniAppCover  = @"https://p26-app-share-sign.byteimg.com/tos-cn-i-awo21zz5bw/im-screenshot/CwcwRjjwNDnESpp4HAYOzT5dB7?lk3s=3783c97d&x-expires=1798641100&x-signature=v2vO0hpnE0KeAJRys%2F%2FLuxQV0ao%3D";
static NSString * const kAHRDefaultMiniAppLynx   = @"aweme://lynxview/?ab_params=im_card_collection&bundle=message_card_wechat_applet/template.js&channel=im_commerce_card_normal_v2&dynamic=1&surl=https%3A%2F%2Flf-dy-sourcecdn-tos.bytegecko.com%2Fobj%2Fbyte-gurd-source%2Ffe%2Fdouyin%2Fim%2Fim_commerce_card_normal_v2%2Fmessage_card_wechat_applet%2Ftemplate.js";
static NSString * const kAHRDefaultMiniAppIdSign = @"{\"id\":\"client_im_share_microapp_\",\"sign\":\"df3e9043a1d1a5cee818f065c35616102e96a70ba5c559ee0c0e8b485864e132\"}";

static BOOL AHRIsByteDanceCDNURL(NSString *urlStr) {
    if (urlStr.length == 0) return NO;
    NSString *host = [[NSURL URLWithString:urlStr].host lowercaseString];
    if (host.length == 0) return NO;
    NSArray<NSString *> *trusted = @[@"byteimg.com", @"bytemaimg.com", @"douyinpic.com", @"toutiaoimg.com", @"snssdk.com"];
    for (NSString *suffix in trusted) {
        if ([host isEqualToString:suffix] || [host hasSuffix:[@"." stringByAppendingString:suffix]]) {
            return YES;
        }
    }
    return NO;
}

static UIImage *AHRResizeCoverIfNeeded(UIImage *image) {
    if (!image) return nil;
    CGSize sz = image.size;
    CGFloat maxDim = MAX(sz.width, sz.height);
    if (maxDim <= 1200.0 && image.scale <= 1.5) return image;
    CGFloat scale = maxDim > 1200.0 ? (1200.0 / maxDim) : 1.0;
    CGSize target = CGSizeMake(round(sz.width * scale), round(sz.height * scale));
    UIGraphicsBeginImageContextWithOptions(target, YES, 1.0);
    [image drawInRect:CGRectMake(0, 0, target.width, target.height)];
    UIImage *outImg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return outImg ?: image;
}

static id AHRCreateBDPShareTask(NSString *appId, NSString *encodedQuery, NSString *title, NSString *imageUrl) {
    Class PMCls   = objc_getClass("BDPSharePrepareModel");
    Class UIDCls  = objc_getClass("BDPUniqueID");
    Class MgrCls  = objc_getClass("BDPShareBusinessManager");
    Class TaskCls = objc_getClass("BDPShareTask");
    if (!PMCls || !UIDCls || !TaskCls) return nil;

    NSString *finalAppId = appId.length ? appId : kAHRDefaultMiniAppID;
    id mgr = (MgrCls && [MgrCls respondsToSelector:@selector(sharedManager)])
        ? ((id(*)(id, SEL))objc_msgSend)(MgrCls, @selector(sharedManager)) : nil;
    NSString *did = @"";
    if (mgr && [mgr respondsToSelector:@selector(deviceIDWithAppID:)]) {
        did = ((id(*)(id, SEL, id))objc_msgSend)(mgr, @selector(deviceIDWithAppID:), finalAppId) ?: @"";
    }
    id hidObj = (mgr && [mgr respondsToSelector:@selector(hostID)]) ? [mgr valueForKey:@"hostID"] : @"1128";
    NSString *hidStr = [hidObj description] ?: @"1128";

    id pm = [[PMCls alloc] init];
    [pm setValue:@"friend_list" forKey:@"channel"];
    [pm setValue:@"friend_list" forKey:@"shareChannel"];
    [pm setValue:@"quick_share" forKey:@"from"];
    [pm setValue:@"cp" forKey:@"functionFrom"];
    [pm setValue:@(1) forKey:@"imMsgType"];
    [pm setValue:(encodedQuery ?: @"") forKey:@"query"];
    [pm setValue:(title ?: kAHRDefaultMiniAppTitle) forKey:@"title"];
    [pm setValue:(title ?: kAHRDefaultMiniAppTitle) forKey:@"desc"];
    [pm setValue:(imageUrl ?: @"") forKey:@"imageUrl"];
    [pm setValue:@"{\"bdp_is_micro_app\":1,\"bdp_share_to_story_type\":2}" forKey:@"extra"];

    id uid = ((id(*)(id, SEL, id, id))objc_msgSend)([UIDCls alloc], @selector(initWithAppID:versionType:), finalAppId, @"current");
    return ((id(*)(id, SEL, id, id, id, id))objc_msgSend)(
        [TaskCls alloc], @selector(initWithPrepareModel:uniqueID:deviceID:hostID:), pm, uid, did, hidStr);
}

void AHRUploadMiniAppCoverImage(UIImage *image, NSString *appId, void (^completion)(NSString *url, NSError *error)) {
    if (!image) {
        if (completion) {
            NSError *e = [NSError errorWithDomain:@"AHRUpload" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"图片为空"}];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, e); });
        }
        return;
    }

    UIImage *normalized = AHRResizeCoverIfNeeded(image);
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            __block id heldTask = AHRCreateBDPShareTask(appId, @"", kAHRDefaultMiniAppTitle, @"");
            if (!heldTask || ![heldTask respondsToSelector:@selector(uploadScreenShot:completion:)]) {
                heldTask = nil;
                NSError *e = [NSError errorWithDomain:@"AHRUpload" code:-2 userInfo:@{NSLocalizedDescriptionKey: @"当前抖音版本缺少 BDPShareTask uploadScreenShot:completion: 接口"}];
                if (completion) completion(nil, e);
                return;
            }
            void (^cb)(NSString *, NSError *) = ^(NSString *url, NSError *err) {
                heldTask = nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if ([url isKindOfClass:[NSString class]] && url.length > 0 && !err) {
                        if (completion) completion(url, nil);
                    } else {
                        NSError *outErr = err ?: [NSError errorWithDomain:@"AHRUpload" code:-3 userInfo:@{NSLocalizedDescriptionKey: @"上传返回地址为空"}];
                        if (completion) completion(nil, outErr);
                    }
                });
            };
            ((void(*)(id, SEL, id, id))objc_msgSend)(heldTask, @selector(uploadScreenShot:completion:), normalized, cb);
        } @catch (NSException *ex) {
            NSError *e = [NSError errorWithDomain:@"AHRUpload" code:-4 userInfo:@{NSLocalizedDescriptionKey: ex.reason ?: @"上传异常"}];
            if (completion) completion(nil, e);
        }
    });
}

void AHRSendMiniAppCard(NSString *convId, NSDictionary *rule) {
    if (convId.length == 0 || !rule) {
        NSLog(@"[CardAutoReply] ❌ AHRSendMiniAppCard 参数缺失: convId=%@ rule=%@", convId, rule);
        return;
    }

    Class ModelCls = objc_getClass("IESIMSendMessageModel");
    if (!ModelCls) {
        NSLog(@"[CardAutoReply] ❌ 缺少 IESIMSendMessageModel，小程序发送中止");
        return;
    }

    NSString *ruleName = [rule[kMR_name] length] ? rule[kMR_name] : @"默认小程序";
    NSString *jumpLink = [rule[kMR_link] length] ? rule[kMR_link] : @"https://tcnetm1i7wl2.doubaoapps.com/app/app_17jg3n877pn/con?alias=xu";
    NSString *title    = [rule[kMR_title] length] ? rule[kMR_title] : kAHRDefaultMiniAppTitle;
    __block NSString *cover = [rule[kMR_cover] length] ? rule[kMR_cover] : kAHRDefaultMiniAppCover;
    NSString *appId    = [rule[kMR_appId] length] ? rule[kMR_appId] : kAHRDefaultMiniAppID;
    NSString *appName  = [rule[kMR_appName] length] ? rule[kMR_appName] : kAHRDefaultMiniAppName;

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @try {
            // 若用户填写了第三方外链封面（非字节 CDN），先拉取并转存到抖音截图 CDN，避免触发 IM 60241 拦截
            if ([cover hasPrefix:@"http"] && !AHRIsByteDanceCDNURL(cover)) {
                NSURL *extURL = [NSURL URLWithString:cover];
                NSData *imgData = extURL ? [NSData dataWithContentsOfURL:extURL] : nil;
                UIImage *extImg = imgData ? [UIImage imageWithData:imgData] : nil;
                if (extImg) {
                    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                    AHRUploadMiniAppCoverImage(extImg, appId, ^(NSString *uploadedURL, NSError *err) {
                        if (uploadedURL.length > 0 && !err) {
                            cover = uploadedURL;
                        } else {
                            NSLog(@"[CardAutoReply] ⚠️ 外链封面转存抖音 CDN 失败，改用默认封面防拦截: %@", err);
                            cover = kAHRDefaultMiniAppCover;
                        }
                        dispatch_semaphore_signal(sem);
                    });
                    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)));
                } else {
                    NSLog(@"[CardAutoReply] ⚠️ 外链封面下载失败，改用默认封面防拦截: %@", cover);
                    cover = kAHRDefaultMiniAppCover;
                }
            }
            NSString *startPage = [NSString stringWithFormat:
                @"pages/web/index?channel_name_2=%@&channel_name_3=%@&jump_link=%@",
                AHRPercentEncodeQueryValue(@"抖音私信"),
                AHRPercentEncodeQueryValue(@"H5链接生成卡片"),
                AHRPercentEncodeQueryValue(jumpLink)];

            NSDateFormatter *df = [[NSDateFormatter alloc] init];
            [df setLocale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
            [df setDateFormat:@"yyyyMMddHHmmss"];
            NSString *uniqId = [NSString stringWithFormat:@"S%@%08x%08x",
                                [df stringFromDate:[NSDate date]],
                                arc4random(), arc4random()];

            NSString *microappSchema = [NSString stringWithFormat:
                @"sslocal://microapp?app_id=%@&bdp_log=%@&referer_info=%@&scene=024001&start_page=%@&uniq_id=%@&version=v2&version_type=current",
                AHRPercentEncodeQueryValue(appId),
                AHRPercentEncodeQueryValue(@"{\"image_type\":\"developer_upload\"}"),
                AHRPercentEncodeQueryValue(@"{}"),
                AHRPercentEncodeQueryValue(startPage),
                uniqId];

            Class CodecCls = objc_getClass("BDPSchemaCodec");
            if (CodecCls) {
                NSURL *rawURL = [NSURL URLWithString:microappSchema];
                if (rawURL &&
                    [CodecCls respondsToSelector:@selector(schemaCodecOptionsFromURL:error:)] &&
                    [CodecCls respondsToSelector:@selector(schemaStringFromCodecOptions:error:)]) {
                    NSError *codecErr = nil;
                    id opts = ((id(*)(id, SEL, id, NSError **))objc_msgSend)(
                        CodecCls, @selector(schemaCodecOptionsFromURL:error:), rawURL, &codecErr);
                    if (opts) {
                        NSError *strErr = nil;
                        NSString *encodedWithSum = ((id(*)(id, SEL, id, NSError **))objc_msgSend)(
                            CodecCls, @selector(schemaStringFromCodecOptions:error:), opts, &strErr);
                        if ([encodedWithSum isKindOfClass:[NSString class]] && encodedWithSum.length > 0) {
                            microappSchema = encodedWithSum;
                        }
                    }
                }
            }

            // 使用 Douyin BDPShareTask 两步接口申请服务端签名并构建 Type 110 小程序卡片
            void (^sendFallback)(void) = ^{
                NSDictionary *bdpLog = @{
                    @"_param_for_special": @"micro_app",
                    @"anchor_id": @"",
                    @"author_id": @"",
                    @"chat_type": @"",
                    @"conversation_id": @"",
                    @"enter_from_merge": @"chat",
                    @"enter_position": @"chat",
                    @"entrance_form": @"share",
                    @"from_uid": @"",
                    @"im_card_type": @"microapp_message_card_wechat_applet",
                    @"im_chat_enter_from": @"",
                    @"is_sender": @"",
                    @"launch_from": @"chat",
                    @"location": @"chat",
                    @"mp_id": appId,
                    @"mp_name": appName,
                    @"previous_page": @"",
                    @"room_id": @"",
                    @"to_uid": @"",
                    @"video_id": @""
                };

                NSDictionary *rawDict = @{
                    @"bottom": @{
                        @"content": cover,
                        @"type": @"im-image",
                        @"ui_info": @{ @"background_1": @"#FFFFFF" }
                    },
                    @"bottom_content": @{ @"type": @"im-image" },
                    @"bottom_left_bottom": @{
                        @"content": @[
                            @{ @"content": @"applet", @"type": @"im-icon" },
                            @{ @"content": @"小程序", @"type": @"im-text" }
                        ],
                        @"type": @"im-graphic-text"
                    },
                    @"content_top": @{
                        @"content": title,
                        @"type": @"im-text"
                    },
                    @"top": @{
                        @"content": @[
                            @{ @"content": kAHRDefaultMiniAppIcon, @"type": @"im-image" },
                            @{ @"content": appName, @"type": @"im-text" }
                        ],
                        @"type": @"im-graphic-text"
                    },
                    @"whole_card": @{
                        @"action_info": @[
                            @{
                                @"action": @"tap",
                                @"event": @"openSchema",
                                @"params": @{
                                    @"params": @{ @"bdp_log": bdpLog },
                                    @"schema": microappSchema
                                }
                            },
                            @{
                                @"action": @"onLoad",
                                @"event": @"preloadMiniApp",
                                @"params": @{ @"schema": microappSchema }
                            },
                            @{
                                @"action": @"onShow",
                                @"event": @"requestAndUpdate",
                                @"extra": @{
                                    @"is_lose_efficacy": @(1),
                                    @"use_local_storage": @(1)
                                },
                                @"params": @{
                                    @"extra_params": @{ @"unique_id": @"client_im_share_microapp_" },
                                    @"method": @"post",
                                    @"params": @{
                                        @"card_type": @"",
                                        @"conversation_short_id": @"",
                                        @"from_uid": @"",
                                        @"message_id": @""
                                    },
                                    @"url": @"https://aweme.snssdk.com/aweme/v1/im/bullet/common_event/request_and_update"
                                }
                            }
                        ],
                        @"extra_info": @{
                            @"card_id": @"",
                            @"is_sendLog_delay": @(1),
                            @"log_info": @{
                                @"_param_for_special": @"micro_app",
                                @"enter_from_merge": @"chat",
                                @"enter_position": @"chat",
                                @"entrance_form": @"share",
                                @"mp_card_type": @"new",
                                @"mp_id": appId,
                                @"mp_name": appName,
                                @"picture_type": @"developer_upload"
                            },
                            @"log_info_click": @{ @"click_type": @"card_im_applet_click" }
                        }
                    }
                };

                NSJSONWritingOptions jsonOpts = 0;
                if (@available(iOS 13.0, *)) {
                    jsonOpts = NSJSONWritingWithoutEscapingSlashes;
                }
                NSData *rawData = [NSJSONSerialization dataWithJSONObject:rawDict options:jsonOpts error:nil];
                NSString *rawStr = rawData ? [[NSString alloc] initWithData:rawData encoding:NSUTF8StringEncoding] : @"{}";
                NSString *descText = [NSString stringWithFormat:@"[小程序]%@", title];

                IESIMSendMessageModel *model = [[ModelCls alloc] initWithConversationId:convId];
                model.messageType = 110;
                model.messageContentDict = @{
                    @"ab_params": @{},
                    @"aweType": @(110144),
                    @"aweme_info": @{},
                    @"cover_url": @{},
                    @"description": descText,
                    @"im_dynamic_patch": @{
                        @"card_key": @"message_card_wechat_applet",
                        @"card_type": @"microapp_message_card_wechat_applet",
                        @"default_height": @(217),
                        @"default_width": @(212),
                        @"id": kAHRDefaultMiniAppIdSign,
                        @"raw_data": rawStr,
                        @"scene_type": @"microapp",
                        @"schema": kAHRDefaultMiniAppLynx
                    },
                    @"is_system_type": @(NO),
                    @"item_id": @"",
                    @"live_info": @{},
                    @"log_params": @{},
                    @"push_detail": descText,
                    @"receiver_description": @"",
                    @"receiver_push_detail": @"",
                    @"schema": @"",
                    @"share_id": @"",
                    @"ui_info": @{}
                };

                AHRDispatchSendMessageModel(model, [NSString stringWithFormat:@"小程序(兜底):%@", ruleName]);
            };

            dispatch_async(dispatch_get_main_queue(), ^{
                @try {
                    Class ResCls = objc_getClass("BDPShareResultModel");
                    NSString *encodedStart = AHRPercentEncodeQueryValue(startPage);
                    __block id heldTask = AHRCreateBDPShareTask(appId, encodedStart, title, cover);

                    if (!ResCls || !heldTask) {
                        heldTask = nil;
                        NSLog(@"[CardAutoReply] ⚠️ 缺少 BDPShareTask 相关类，降级本地构造发送");
                        sendFallback();
                        return;
                    }

                    void (^resCB)(id, NSError *) = ^(id resObj, NSError *err) {
                        @try {
                            if (!resObj || err) {
                                NSLog(@"[CardAutoReply] ❌ 小程序 share_message 失败: %@", err);
                                heldTask = nil;
                                sendFallback();
                                return;
                            }
                            id resModel = [resObj isKindOfClass:ResCls] ? resObj : [[ResCls alloc] init];
                            @try {
                                if ([resObj isKindOfClass:[NSDictionary class]]) {
                                    NSDictionary *rd = (NSDictionary *)resObj;
                                    if (rd[@"token"]) [resModel setValue:rd[@"token"] forKey:@"token"];
                                    if (rd[@"ug_url"]) [resModel setValue:rd[@"ug_url"] forKey:@"ugUrl"];
                                    if (rd[@"mini_image_url"]) [resModel setValue:rd[@"mini_image_url"] forKey:@"miniImageUrl"];
                                    if (rd[@"share_extra"]) [resModel setValue:rd[@"share_extra"] forKey:@"extra"];
                                }
                                [resModel setValue:@"friend_list" forKey:@"channel"];
                                [resModel setValue:@"friend_list" forKey:@"shareChannel"];
                                [resModel setValue:@"quick_share" forKey:@"from"];
                                [resModel setValue:appId forKey:@"appId"];
                                [resModel setValue:@(1) forKey:@"appType"];
                                [resModel setValue:@(1) forKey:@"imMsgType"];
                                [resModel setValue:encodedStart forKey:@"query"];
                                [resModel setValue:microappSchema forKey:@"schema"];
                                [resModel setValue:cover forKey:@"imageUrl"];
                                [resModel setValue:appName forKey:@"appName"];
                                [resModel setValue:kAHRDefaultMiniAppIcon forKey:@"appIcon"];
                                [resModel setValue:title forKey:@"title"];
                                [resModel setValue:title forKey:@"desc"];
                            } @catch (NSException *ex) {
                                NSLog(@"[CardAutoReply] ⚠️ 填充 BDPShareResultModel 异常: %@", ex);
                            }

                            void (^msgCB)(NSDictionary *, NSError *) = ^(NSDictionary *msgDict, NSError *err2) {
                                @try {
                                    NSDictionary *payload = ([msgDict isKindOfClass:[NSDictionary class]] && msgDict[@"im_dynamic_patch"])
                                        ? msgDict
                                        : ([msgDict[@"data"] isKindOfClass:[NSDictionary class]] ? msgDict[@"data"] : nil);
                                    if ([payload isKindOfClass:[NSDictionary class]] && payload[@"im_dynamic_patch"]) {
                                        NSMutableDictionary *mc = [payload mutableCopy];
                                        if (!mc[@"aweType"]) mc[@"aweType"] = @(110144);
                                        if (!mc[@"aweme_info"]) mc[@"aweme_info"] = @{};
                                        if (!mc[@"cover_url"]) mc[@"cover_url"] = @{};
                                        if (!mc[@"live_info"]) mc[@"live_info"] = @{};
                                        if (!mc[@"ab_params"]) mc[@"ab_params"] = @{};
                                        if (!mc[@"log_params"]) mc[@"log_params"] = @{};
                                        if (!mc[@"ui_info"]) mc[@"ui_info"] = @{};
                                        if (!mc[@"item_id"]) mc[@"item_id"] = @"";
                                        if (!mc[@"schema"]) mc[@"schema"] = @"";
                                        if (!mc[@"share_id"]) mc[@"share_id"] = @"";
                                        if (!mc[@"receiver_description"]) mc[@"receiver_description"] = @"";
                                        if (!mc[@"receiver_push_detail"]) mc[@"receiver_push_detail"] = @"";

                                        IESIMSendMessageModel *signedModel = [[ModelCls alloc] initWithConversationId:convId];
                                        signedModel.messageType = 110;
                                        signedModel.messageContentDict = mc;
                                        AHRDispatchSendMessageModel(signedModel, [NSString stringWithFormat:@"小程序:%@", ruleName]);
                                    } else {
                                        NSLog(@"[CardAutoReply] ❌ 小程序 share_content 失败: err=%@ dict=%@", err2, msgDict);
                                        sendFallback();
                                    }
                                } @catch (NSException *ex2) {
                                    NSLog(@"[CardAutoReply] ❌ 小程序 share_content 回调异常: %@", ex2);
                                    sendFallback();
                                }
                                heldTask = nil;
                            };
                            ((void(*)(id, SEL, id, id))objc_msgSend)(
                                heldTask, @selector(requestShareMsgContentWithShareResultModel:completion:), resModel, msgCB);
                        } @catch (NSException *ex1) {
                            NSLog(@"[CardAutoReply] ❌ 小程序 share_message 回调异常: %@", ex1);
                            heldTask = nil;
                            sendFallback();
                        }
                    };
                    ((void(*)(id, SEL, id))objc_msgSend)(heldTask, @selector(requestShareResultModelWithCompletion:), resCB);
                } @catch (NSException *e) {
                    NSLog(@"[CardAutoReply] ❌ 小程序签名流程异常: %@", e);
                    sendFallback();
                }
            });
        } @catch (NSException *e) {
            NSLog(@"[CardAutoReply] ❌ 小程序卡片发送异常: %@", e);
        }
    });
}

#pragma mark - 自动回复逻辑处理

static void AHRHandleIncoming(NSString *convId, NSString *text) {
    if (![AHRStore enabled]) {
        NSLog(@"[CardAutoReply] 收到消息但插件未启用，跳过");
        return;
    }
    if (convId.length == 0 || text.length == 0) return;

    NSDictionary *rule = [AHRStore matchRuleForText:text];
    if (!rule) {
        NSLog(@"[CardAutoReply] 消息未命中任何规则且无默认卡片: text=%@", text);
        return;
    }
    if (![AHRStore canSendForConversation:convId]) {
        NSLog(@"[CardAutoReply] 会话 %@ 处于冷却期中，跳过回复", convId);
        return;
    }

    [AHRStore markSentForConversation:convId];
    NSLog(@"[CardAutoReply] 🎯 命中规则 conv=%@ text=%@ -> 0.8秒后回复卡片", convId, text);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        AHRSendCard(convId, rule);
    });
}

#pragma mark - Hook: 捕获当前会话

%hook AWEIMMessageListDataComponent

- (void)setListViewModel:(id)vm {
    %orig;
    @try {
        if ([vm respondsToSelector:@selector(conversation)]) {
            id conv = [vm valueForKey:@"conversation"];
            if ([conv respondsToSelector:@selector(conversationID)]) {
                id cid = [conv valueForKey:@"conversationID"];
                if ([cid isKindOfClass:[NSString class]] && [(NSString *)cid length]) {
                    AHRSetActiveConversationID(cid);
                }
            }
        }
    } @catch (__unused NSException *e) {}
}

%end


%hook AWEIMChatViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    @try {
        for (NSString *k in @[@"conversationID", @"cid", @"sessionID"]) {
            id cid = [self valueForKey:k];
            if ([cid isKindOfClass:[NSString class]] && [(NSString *)cid length]) {
                AHRSetActiveConversationID(cid);
                break;
            }
        }
    } @catch (__unused NSException *e) {}
}

%end


#pragma mark - 抓包与转储工具

static void AHRDumpMessage(id m) {
    if (!m) return;
    @try {
        long long mType = 0;
        if ([m respondsToSelector:@selector(messageType)]) {
            mType = ((long long(*)(id, SEL))objc_msgSend)(m, @selector(messageType));
        }

        id content = nil;
        if ([m respondsToSelector:@selector(content)]) {
            content = ((id(*)(id, SEL))objc_msgSend)(m, @selector(content));
        }

        id ext = nil;
        if ([m respondsToSelector:@selector(ext)]) {
            ext = ((id(*)(id, SEL))objc_msgSend)(m, @selector(ext));
        }

        id localExt = nil;
        if ([m respondsToSelector:@selector(localExt)]) {
            localExt = ((id(*)(id, SEL))objc_msgSend)(m, @selector(localExt));
        }

        NSMutableDictionary *dump = [NSMutableDictionary dictionary];
        dump[@"messageType"] = @(mType);
        dump[@"sender"] = [m respondsToSelector:@selector(sender)] ? @(((long long(*)(id, SEL))objc_msgSend)(m, @selector(sender))) : @(0);
        dump[@"convId"] = [m respondsToSelector:@selector(belongingConversationIdentifier)] ? (((id(*)(id, SEL))objc_msgSend)(m, @selector(belongingConversationIdentifier)) ?: @"") : @"";
        dump[@"content"] = content ?: @"";
        dump[@"ext"] = ext ?: @"";
        dump[@"localExt"] = localExt ?: @"";

        NSString *jsonStr = nil;
        @try {
            if ([NSJSONSerialization isValidJSONObject:dump]) {
                NSData *data = [NSJSONSerialization dataWithJSONObject:dump options:NSJSONWritingPrettyPrinted error:nil];
                jsonStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            }
        } @catch (__unused NSException *e) {}

        if (!jsonStr) {
            jsonStr = [NSString stringWithFormat:@"type=%lld\ncontent=%@\next=%@\nlocalExt=%@", mType, content, ext, localExt];
        }

        NSLog(@"\n========== [抓包卡片 DUMP START] ==========\n%@\n========== [抓包卡片 DUMP END] ==========\n", jsonStr);

        // 同步追加写入沙盒 card_dump.txt 与 /tmp/card_dump.txt，方便用 Filza 直接查看
        @try {
            NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
            NSString *logLine = [NSString stringWithFormat:@"\n--- [%@] ---\n%@\n", [NSDate date], jsonStr];
            NSArray *targets = @[
                [docs stringByAppendingPathComponent:@"card_dump.txt"],
                @"/tmp/card_dump.txt",
                @"/var/mobile/Documents/card_dump.txt"
            ];
            for (NSString *filePath in targets) {
                @try {
                    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:filePath];
                    if (!fh) {
                        [logLine writeToFile:filePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
                    } else {
                        [fh seekToEndOfFile];
                        [fh writeData:[logLine dataUsingEncoding:NSUTF8StringEncoding]];
                        [fh closeFile];
                    }
                } @catch (__unused NSException *e) {}
            }
        } @catch (__unused NSException *e) {}
    } @catch (NSException *e) {
        NSLog(@"[CardAutoReply] Dump 失败: %@", e);
    }
}

#pragma mark - 私信批量分发处理

static void AHRProcessIncomingMessages(id messages, id conv, id notifierInstance) {
    if (![messages isKindOfClass:[NSArray class]]) return;

    long long myUid = AHRCurrentUID(notifierInstance);

    for (id m in (NSArray *)messages) {
        @try {
            // 【核心抓包入口】先对收到的任意消息进行无死角 Dump，无论是否为文本
            AHRDumpMessage(m);

            // 排除自己发出的消息
            long long senderUid = 0;
            if ([m respondsToSelector:@selector(sender)]) {
                senderUid = ((long long(*)(id, SEL))objc_msgSend)(m, @selector(sender));
            }
            if (myUid != 0 && senderUid == myUid) continue;

            if ([m respondsToSelector:@selector(sendFromMe)]) {
                BOOL isFromMe = ((BOOL(*)(id, SEL))objc_msgSend)(m, @selector(sendFromMe));
                if (isFromMe) continue;
            }

            NSString *text = AHRTIMXText(m);
            NSLog(@"[CardAutoReply] 收到私信: sender=%lld text=%@", senderUid, text);
            if (text.length == 0) continue;

            NSString *convId = nil;
            if ([m respondsToSelector:@selector(belongingConversationIdentifier)]) {
                convId = ((id(*)(id, SEL))objc_msgSend)(m, @selector(belongingConversationIdentifier));
            }
            if (convId.length == 0 && [conv respondsToSelector:@selector(conversationID)]) {
                convId = ((id(*)(id, SEL))objc_msgSend)(conv, @selector(conversationID));
            }
            if (convId.length == 0 && [conv respondsToSelector:@selector(conversationId)]) {
                convId = ((id(*)(id, SEL))objc_msgSend)(conv, @selector(conversationId));
            }

            if (convId.length > 0) {
                AHRSetActiveConversationID(convId);
            }

            AHRHandleIncoming(convId, text);
        } @catch (__unused NSException *e) {}
    }
}

#pragma mark - Hook: 全局收私信 (同时监听一级主私信与三方私信)

%hook TIMXOConversationNotifier

- (void)didInsertNewMessages:(id)messages belongingConversation:(id)conv {
    %orig;
    @try {
        AHRProcessIncomingMessages(messages, conv, self);
    } @catch (NSException *e) {
        NSLog(@"[CardAutoReply] TIMXOConversationNotifier 全局hook异常: %@", e);
    }
}

%end


%hook TIMXOThirdPartyConversationNotifier

- (void)didInsertNewMessages:(id)messages belongingConversation:(id)conv {
    %orig;
    @try {
        AHRProcessIncomingMessages(messages, conv, self);
    } @catch (NSException *e) {
        NSLog(@"[CardAutoReply] TIMXOThirdPartyConversationNotifier 全局hook异常: %@", e);
    }
}

%end

