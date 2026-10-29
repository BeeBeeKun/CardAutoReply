#pragma once
#import <UIKit/UIKit.h>

// 存储 key
static NSString * const kAHRDefaults      = @"AHRCardAutoReply.rules";       // 规则数组
static NSString * const kAHREnabled       = @"AHRCardAutoReply.enabled";     // 总开关
static NSString * const kAHRCooldownMin   = @"AHRCardAutoReply.cooldownMin"; // 冷却分钟
static NSString * const kAHRLastSend      = @"AHRCardAutoReply.lastSend";    // 会话->时间戳

// 每条规则的字段
static NSString * const kR_keyword = @"keyword"; // 空 = 默认卡片(兜底)
static NSString * const kR_cover   = @"cover";
static NSString * const kR_title   = @"title";
static NSString * const kR_desc    = @"desc";
static NSString * const kR_link    = @"link";
static NSString * const kR_exact   = @"exact";   // 1=精准(整条消息等于关键词) 0=模糊(包含)

@interface AHRStore : NSObject
+ (BOOL)enabled;
+ (void)setEnabled:(BOOL)e;
+ (NSInteger)cooldownMinutes;
+ (void)setCooldownMinutes:(NSInteger)m;
+ (NSMutableArray<NSMutableDictionary *> *)rules;
+ (void)saveRules:(NSArray *)rules;
+ (NSDictionary *)matchRuleForText:(NSString *)text;
+ (BOOL)canSendForConversation:(NSString *)convID;
+ (void)markSentForConversation:(NSString *)convID;
@end

@interface AHRCardAutoReplyEditor : UITableViewController
+ (void)present;
@end

#ifdef __cplusplus
extern "C" {
#endif

// 发送卡片函数 (公开给面板与测试按钮调用)
void AHRSendCard(NSString *convId, NSDictionary *rule);

// 获取/记录当前活跃的会话 ID
NSString *AHRGetActiveConversationID(void);
void AHRSetActiveConversationID(NSString *cid);

#ifdef __cplusplus
}
#endif
