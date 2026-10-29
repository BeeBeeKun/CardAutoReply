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

static NSString *AHRWrapAwemeWebViewURL(NSString *targetUrl) {
    if (!targetUrl || targetUrl.length == 0) return @"";
    if ([targetUrl hasPrefix:@"aweme://"]) return targetUrl;
    
    // 对特殊字符进行 URL 编码
    NSMutableCharacterSet *set = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    [set removeCharactersInString:@":/?#[]@!$&'()*+,;="];
    NSString *encoded = [targetUrl stringByAddingPercentEncodingWithAllowedCharacters:set];
    return [NSString stringWithFormat:@"aweme://webview/?url=%@&%%", encoded];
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

            NSLog(@"[CardAutoReply] 🚀 准备发送【%@】外壳卡片: conv=%@ type=%lld aweType=%@ title=%@",
                  shell, convId, (long long)model.messageType, contentDict[@"aweType"], finalTitle);
            if ([sender respondsToSelector:@selector(asyncSendMessage:completion:)]) {
                [sender asyncSendMessage:model completion:^(id result){
                    @try {
                        if ([result isKindOfClass:[NSError class]])
                            NSLog(@"[CardAutoReply] ❌ 发送失败: %@", result);
                        else
                            NSLog(@"[CardAutoReply] ✅ 发送成功/回调 result=%@ (类:%@)", result, [result class]);
                    } @catch (__unused NSException *e) {}
                }];
            } else if ([sender respondsToSelector:@selector(sendMessage:)]) {
                [sender sendMessage:model];
                NSLog(@"[CardAutoReply] ✅ 已调用 sendMessage:(同步)");
            } else {
                NSLog(@"[CardAutoReply] ❌ IESIMMessageSender 无可用发送方法");
            }
        } @catch (NSException *e) {
            NSLog(@"[CardAutoReply] ❌ 发送异常: %@", e);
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
