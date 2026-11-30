#pragma once
#import <UIKit/UIKit.h>

// 存储 key
static NSString * const kAHRDefaults      = @"AHRCardAutoReply.rules";       // 规则数组
static NSString * const kAHRMiniAppRules  = @"AHRCardAutoReply.miniAppRules";// 小程序卡片规则数组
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
static NSString * const kR_shell   = @"shell";   // 外壳样式: duoshan | link | qishui | doubao | toutiao

// 小程序卡片规则字段
static NSString * const kMR_name    = @"name";    // 规则名称 (如 xu)
static NSString * const kMR_link    = @"link";    // 跳转链接 (jump_link)
static NSString * const kMR_title   = @"title";   // 卡片标题 (默认: 点击咨询)
static NSString * const kMR_cover   = @"cover";   // 封面图片 URL
static NSString * const kMR_appId   = @"appId";   // 小程序 AppID (默认: ttdffea94340c22af901)
static NSString * const kMR_appName = @"appName"; // 小程序名称 (默认: 成长伙伴)

// 外壳样式常量
static NSString * const kAHRShellDuoshan = @"duoshan"; // 多闪 (免风控·推荐)
static NSString * const kAHRShellLink    = @"link";    // 网页链接 (标准H5)
static NSString * const kAHRShellQishui  = @"qishui";  // 汽水音乐
static NSString * const kAHRShellDoubao  = @"doubao";  // 豆包
static NSString * const kAHRShellToutiao = @"toutiao"; // 今日头条

@interface AHRStore : NSObject
+ (BOOL)enabled;
+ (void)setEnabled:(BOOL)e;
+ (NSInteger)cooldownMinutes;
+ (void)setCooldownMinutes:(NSInteger)m;
+ (NSMutableArray<NSMutableDictionary *> *)rules;
+ (void)saveRules:(NSArray *)rules;
+ (NSMutableArray<NSMutableDictionary *> *)miniAppRules;
+ (void)saveMiniAppRules:(NSArray *)rules;
+ (NSDictionary *)matchRuleForText:(NSString *)text;
+ (BOOL)canSendForConversation:(NSString *)convID;
+ (void)markSentForConversation:(NSString *)convID;
@end

@interface AHRChatImageItem : NSObject
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *localPath;
@property (nonatomic, assign) NSTimeInterval timestamp;
@property (nonatomic, strong) UIImage *cachedImage;
@end

@interface AHRCardAutoReplyEditor : UITableViewController
+ (void)present;
@end

@interface AHRMiniAppEditor : UITableViewController
+ (void)present;
@end

#ifdef __cplusplus
extern "C" {
#endif

// 发送卡片函数 (公开给面板与测试按钮调用)
void AHRSendCard(NSString *convId, NSDictionary *rule);

// 发送小程序卡片函数 (Type 110, aweType 110144)
void AHRSendMiniAppCard(NSString *convId, NSDictionary *rule);

// 上传本地封面图至抖音小程序截图 CDN（返回 byteimg.com URL，可复用约 30 天）
void AHRUploadMiniAppCoverImage(UIImage *image, NSString *appId, void (^completion)(NSString *url, NSError *error));

// 获取/记录当前活跃的会话 ID
NSString *AHRGetActiveConversationID(void);
void AHRSetActiveConversationID(NSString *cid);

// 从本地 SQLite 数据库扫描提取当前聊天的图片
NSArray<AHRChatImageItem *> *AHRGetChatImages(NSString *targetCid);

#ifdef __cplusplus
}
#endif
