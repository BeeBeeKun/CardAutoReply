// ============================================================================
//  CardAutoReply 入口集成 —— 聊天「+」面板 AWEIMPlusPanelView 九宫格
//  注入两项：
//    1. 「发送卡片」—— 主动向当前聊天发送配置好的卡片（单规则确认发、多规则选发）
//    2. 「自动回复卡片」—— 打开规则配置与设置面板
// ============================================================================

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "CardAutoReply.h"

static NSString * const kAHRPanelItemSettings        = @"自动回复卡片";
static NSString * const kAHRPanelItemSendCard        = @"发送卡片";
static NSString * const kAHRPanelItemMiniAppSettings = @"小程序卡片";
static NSString * const kAHRPanelItemSendMiniApp     = @"发送小程序";
static NSString * const kAHRIconURL = @"https://cayeye.uno/cared.png";

static BOOL AHRIsOurPanelLabel(NSString *label) {
    if (![label isKindOfClass:[NSString class]]) return NO;
    return [label isEqualToString:kAHRPanelItemSettings]
        || [label isEqualToString:kAHRPanelItemSendCard]
        || [label isEqualToString:kAHRPanelItemMiniAppSettings]
        || [label isEqualToString:kAHRPanelItemSendMiniApp];
}

@interface AWEIMPlatformChatPanelModel : NSObject
@property (nonatomic) unsigned long long chatPanelType;
@property (copy, nonatomic) NSString *panelTitle;
@property (copy, nonatomic) NSString *panelIconUrlLight;
@property (copy, nonatomic) NSString *panelIconUrlDark;
@property (nonatomic) unsigned long long showStatus;
@property (nonatomic) unsigned long long actionType;
@property (copy, nonatomic) NSString *action;
@property (nonatomic) BOOL needCheckAvailable;
@end

@interface AWEIMChatPanelModel : NSObject
@property (copy, nonatomic) NSString *labelText;
@property (retain, nonatomic) UIImage *buttonImage;
@property (nonatomic) BOOL isUnavailable;
@property (nonatomic) unsigned long long platformModelType;
@property (nonatomic) unsigned long long modelType;
@property (retain, nonatomic) AWEIMPlatformChatPanelModel *platformChatPanelModel;
@property (copy, nonatomic) id didSelectedAction;
@property (copy, nonatomic) NSString *iconUrlLight;
@property (copy, nonatomic) NSString *iconUrlDark;
- (id)initWithDefault;
@end

@interface AWEIMPlusPanelView : UIView
@property (retain, nonatomic) NSArray *chatPanelModelArray;
@property (retain, nonatomic) UICollectionView *collectionView;
- (void)ahr_inject:(NSString *)from;
@end

static UIImage *gAHRRemoteIcon = nil;
static UIImage *AHRRemoteIcon(void) { return gAHRRemoteIcon; }

static void AHRPreloadRemoteIcon(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @try {
            NSURL *u = [NSURL URLWithString:kAHRIconURL];
            if (!u) return;
            NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:u
                completionHandler:^(NSData *d, NSURLResponse *resp, NSError *err) {
                if (d.length) {
                    UIImage *im = [UIImage imageWithData:d];
                    if (im) dispatch_async(dispatch_get_main_queue(), ^{ gAHRRemoteIcon = im; });
                }
            }];
            [task resume];
        } @catch (__unused NSException *e) {}
    });
}

static UIImageView *AHRFindImageView(UIView *v) {
    if (!v) return nil;
    for (UIView *sub in v.subviews) {
        if ([sub isKindOfClass:UIImageView.class] &&
            sub.bounds.size.width >= 16 && sub.bounds.size.height >= 16)
            return (UIImageView *)sub;
        UIImageView *r = AHRFindImageView(sub);
        if (r) return r;
    }
    return nil;
}

static UIViewController *AHRFindViewController(UIView *v) {
    UIResponder *r = v;
    while (r) {
        if ([r isKindOfClass:[UIViewController class]]) return (UIViewController *)r;
        r = [r nextResponder];
    }
    return nil;
}

static NSString *AHRFindConversationIdForView(UIView *view) {
    UIViewController *vc = AHRFindViewController(view);
    if (vc) {
        for (NSString *key in @[ @"conversationID", @"conversationId", @"cid", @"sessionID" ]) {
            @try {
                id val = [vc valueForKey:key];
                if ([val isKindOfClass:[NSString class]] && [(NSString *)val length]) {
                    return (NSString *)val;
                }
            } @catch (__unused NSException *e) {}
        }
        for (NSString *keyPath in @[
            @"conversation.conversationID",
            @"conversation.conversationId",
            @"listViewModel.conversation.conversationID",
            @"listViewModel.conversation.conversationId",
            @"viewModel.conversationID",
            @"viewModel.conversationId",
            @"dataComponent.listViewModel.conversation.conversationID",
            @"chatDataComponent.listViewModel.conversation.conversationID"
        ]) {
            @try {
                id val = [vc valueForKeyPath:keyPath];
                if ([val isKindOfClass:[NSString class]] && [(NSString *)val length]) {
                    return (NSString *)val;
                }
            } @catch (__unused NSException *e) {}
        }
    }
    NSString *active = AHRGetActiveConversationID();
    if (active.length) return active;
    return nil;
}

// 主动发送卡片处理
static void AHRHandleSendCard(UIView *panelView) {
    UIViewController *top = AHRFindViewController(panelView);
    if (!top) {
        UIWindow *w = UIApplication.sharedApplication.keyWindow;
        top = w.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
    }
    if (!top) return;

    NSArray *rules = [AHRStore rules];
    if (rules.count == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"暂无卡片规则"
            message:@"请先在「自动回复卡片」中添加至少一条卡片规则！"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"去添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [AHRCardAutoReplyEditor present];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
        return;
    }

    NSString *convId = AHRFindConversationIdForView(panelView);
    if (convId.length == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"未检测到当前会话"
            message:@"未能自动获取当前私信会话ID，请先发送任意一条消息后再试。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
        return;
    }

    if (rules.count == 1) {
        NSDictionary *rule = rules[0];
        NSString *title = rule[kR_title];
        if (!title.length) title = @"默认卡片";
        NSString *shell = rule[kR_shell] ?: kAHRShellDuoshan;
        NSString *sName = @"多闪";
        if ([shell isEqualToString:kAHRShellLink]) sName = @"网页链接";
        else if ([shell isEqualToString:kAHRShellQishui]) sName = @"汽水音乐";
        else if ([shell isEqualToString:kAHRShellDoubao]) sName = @"豆包";
        else if ([shell isEqualToString:kAHRShellToutiao]) sName = @"今日头条";

        NSString *msg = [NSString stringWithFormat:@"确认向当前聊天发送卡片：\n【%@】外壳: %@？", title, sName];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"主动发送卡片"
            message:msg
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"确认发送" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            AHRSendCard(convId, rule);
            NSLog(@"[CardAutoReply] 用户主动发送单张卡片: conv=%@ shell=%@ title=%@", convId, sName, title);
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
        return;
    }

    UIAlertController *actionSheet = [UIAlertController alertControllerWithTitle:@"选择要发送的卡片"
        message:@"点击卡片将立即发送到当前聊天"
        preferredStyle:UIAlertControllerStyleActionSheet];

    for (NSInteger i = 0; i < (NSInteger)rules.count; i++) {
        NSDictionary *r = rules[i];
        NSString *title = r[kR_title];
        if (!title.length) {
            title = [r[kR_keyword] length] ? [NSString stringWithFormat:@"关键词: %@", r[kR_keyword]] : [NSString stringWithFormat:@"卡片 %ld (默认)", (long)(i + 1)];
        }
        NSString *shell = r[kR_shell] ?: kAHRShellDuoshan;
        NSString *sName = @"多闪";
        if ([shell isEqualToString:kAHRShellLink]) sName = @"网页";
        else if ([shell isEqualToString:kAHRShellQishui]) sName = @"汽水";
        else if ([shell isEqualToString:kAHRShellDoubao]) sName = @"豆包";
        else if ([shell isEqualToString:kAHRShellToutiao]) sName = @"头条";

        NSString *btnTitle = [NSString stringWithFormat:@"[%@] %@", sName, title];
        [actionSheet addAction:[UIAlertAction actionWithTitle:btnTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            AHRSendCard(convId, r);
            NSLog(@"[CardAutoReply] 用户主动选择发送卡片[%ld]: conv=%@ shell=%@ title=%@", (long)i, convId, sName, title);
        }]];
    }

    [actionSheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

    if (actionSheet.popoverPresentationController) {
        actionSheet.popoverPresentationController.sourceView = panelView;
        actionSheet.popoverPresentationController.sourceRect = panelView.bounds;
    }

    [top presentViewController:actionSheet animated:YES completion:nil];
}

// 主动发送小程序卡片处理
static void AHRHandleSendMiniApp(UIView *panelView) {
    UIViewController *top = AHRFindViewController(panelView);
    if (!top) {
        UIWindow *w = UIApplication.sharedApplication.keyWindow;
        top = w.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
    }
    if (!top) return;

    NSArray *rules = [AHRStore miniAppRules];
    if (rules.count == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"暂无小程序规则"
            message:@"请先在「小程序卡片」中添加至少一条小程序规则！"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"去添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [AHRMiniAppEditor present];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
        return;
    }

    NSString *convId = AHRFindConversationIdForView(panelView);
    if (convId.length == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"未检测到当前会话"
            message:@"未能自动获取当前私信会话ID，请先发送任意一条消息后再试。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
        return;
    }

    UIAlertController *actionSheet = [UIAlertController alertControllerWithTitle:@"选择要发送的小程序规则"
        message:@"点击对应规则将立即发送 Type 110 小程序卡片"
        preferredStyle:UIAlertControllerStyleActionSheet];

    for (NSInteger i = 0; i < (NSInteger)rules.count; i++) {
        NSDictionary *r = rules[i];
        NSString *name  = [r[kMR_name] length] ? r[kMR_name] : [NSString stringWithFormat:@"规则 %ld", (long)(i + 1)];
        NSString *title = [r[kMR_title] length] ? r[kMR_title] : @"点击咨询";
        NSString *btnTitle = [NSString stringWithFormat:@"🧩 %@ · %@", name, title];
        [actionSheet addAction:[UIAlertAction actionWithTitle:btnTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            AHRSendMiniAppCard(convId, r);
            NSLog(@"[CardAutoReply] 用户选择发送小程序[%ld]: conv=%@ name=%@ link=%@", (long)i, convId, name, r[kMR_link]);
        }]];
    }

    [actionSheet addAction:[UIAlertAction actionWithTitle:@"去管理小程序规则..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [AHRMiniAppEditor present];
    }]];
    [actionSheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

    if (actionSheet.popoverPresentationController) {
        actionSheet.popoverPresentationController.sourceView = panelView;
        actionSheet.popoverPresentationController.sourceRect = panelView.bounds;
    }

    [top presentViewController:actionSheet animated:YES completion:nil];
}

static BOOL AHREnsurePanelItem(NSMutableArray *newArr, Class MC, unsigned long long sModelType,
                               NSString *labelText, UIImage *icon, NSUInteger insertIndex,
                               void (^actionBlock)(void)) {
    for (id m in newArr) {
        @try {
            if ([[m valueForKey:@"labelText"] isEqualToString:labelText]) {
                return NO;
            }
        } @catch (__unused NSException *e) {}
    }

    AWEIMChatPanelModel *item = [[MC alloc] initWithDefault];
    if (!item) return NO;

    item.modelType = sModelType;
    item.isUnavailable = NO;
    item.labelText = labelText;
    @try {
        if ([item respondsToSelector:@selector(setIconUrlLight:)]) {
            ((void(*)(id, SEL, id))objc_msgSend)(item, @selector(setIconUrlLight:), kAHRIconURL);
            ((void(*)(id, SEL, id))objc_msgSend)(item, @selector(setIconUrlDark:),  kAHRIconURL);
        }
    } @catch (__unused NSException *e) {}
    if (icon) item.buttonImage = icon;
    item.didSelectedAction = actionBlock;

    NSUInteger safeIdx = MIN(insertIndex, newArr.count);
    [newArr insertObject:item atIndex:safeIdx];
    return YES;
}

%hook AWEIMPlusPanelView

%new
- (void)ahr_inject:(NSString *)from {
    @try {
        NSArray *arr = self.chatPanelModelArray;
        if (![arr isKindOfClass:[NSArray class]]) return;

        Class MC = objc_getClass("AWEIMChatPanelModel");
        if (!MC) return;

        AWEIMChatPanelModel *sibling = nil;
        for (id m in arr) {
            @try {
                if ([m isKindOfClass:MC] && ![(AWEIMChatPanelModel *)m platformChatPanelModel]) {
                    sibling = m;
                    break;
                }
            } @catch (__unused NSException *e) {}
        }
        unsigned long long sModelType = sibling ? sibling.modelType : 0;

        NSMutableArray *newArr = [arr mutableCopy];
        BOOL modified = NO;

        AHRPreloadRemoteIcon();
        UIImage *icon = AHRRemoteIcon();
        __weak typeof(self) weakSelf = self;

        // 1. 注入「发送卡片」项
        modified |= AHREnsurePanelItem(newArr, MC, sModelType, kAHRPanelItemSendCard, icon, 0, ^{
            NSLog(@"[CardAutoReply] 面板「发送卡片」被点击");
            NSString *cid = AHRFindConversationIdForView(weakSelf);
            if (cid.length) AHRSetActiveConversationID(cid);
            AHRHandleSendCard(weakSelf);
        });

        // 2. 注入「自动回复卡片」项
        modified |= AHREnsurePanelItem(newArr, MC, sModelType, kAHRPanelItemSettings, icon, 1, ^{
            NSLog(@"[CardAutoReply] 面板「自动回复卡片」设置被点击");
            NSString *cid = AHRFindConversationIdForView(weakSelf);
            if (cid.length) AHRSetActiveConversationID(cid);
            Class ed = objc_getClass("AHRCardAutoReplyEditor");
            if ([ed respondsToSelector:@selector(present)]) {
                ((void(*)(id, SEL))objc_msgSend)(ed, @selector(present));
            }
        });

        // 3. 注入「发送小程序」项
        modified |= AHREnsurePanelItem(newArr, MC, sModelType, kAHRPanelItemSendMiniApp, icon, 2, ^{
            NSLog(@"[CardAutoReply] 面板「发送小程序」被点击");
            NSString *cid = AHRFindConversationIdForView(weakSelf);
            if (cid.length) AHRSetActiveConversationID(cid);
            AHRHandleSendMiniApp(weakSelf);
        });

        // 4. 注入「小程序卡片」项
        modified |= AHREnsurePanelItem(newArr, MC, sModelType, kAHRPanelItemMiniAppSettings, icon, 3, ^{
            NSLog(@"[CardAutoReply] 面板「小程序卡片」设置被点击");
            NSString *cid = AHRFindConversationIdForView(weakSelf);
            if (cid.length) AHRSetActiveConversationID(cid);
            Class ed = objc_getClass("AHRMiniAppEditor");
            if ([ed respondsToSelector:@selector(present)]) {
                ((void(*)(id, SEL))objc_msgSend)(ed, @selector(present));
            }
        });

        if (modified) {
            self.chatPanelModelArray = [newArr copy];
            [self.collectionView reloadData];
        }
    } @catch (NSException *e) {
        NSLog(@"[CardAutoReply] ahr_inject 异常: %@", e);
    }
}

- (void)setChatPanelModelArray:(NSArray *)arr {
    %orig;
    [self ahr_inject:@"setChatPanelModelArray"];
}

- (void)reloadData {
    %orig;
    [self ahr_inject:@"reloadData"];
}

- (void)reloadDataWithPlatformChatPanelModels {
    %orig;
    [self ahr_inject:@"reloadDataWithPlatform"];
}

- (void)updateDataSource:(id)a0 {
    %orig;
    [self ahr_inject:@"updateDataSource"];
}

- (void)layoutSubviews {
    %orig;
    [self ahr_inject:@"layoutSubviews"];
}

- (id)collectionView:(id)cv cellForItemAtIndexPath:(NSIndexPath *)ip {
    id cell = %orig;
    @try {
        NSArray *arr = self.chatPanelModelArray;
        long long idx = ip.item;
        if ([self respondsToSelector:@selector(realItemIndexFromIndexPath:)])
            idx = ((long long(*)(id, SEL, id))objc_msgSend)(self, @selector(realItemIndexFromIndexPath:), ip);
        if (idx >= 0 && idx < (long long)arr.count) {
            id m = arr[idx];
            NSString *label = [m valueForKey:@"labelText"];
            if (AHRIsOurPanelLabel(label) &&
                [cell isKindOfClass:UIView.class]) {
                UIView *root = [cell respondsToSelector:@selector(contentView)] ? [cell contentView] : cell;
                UIImageView *iv = AHRFindImageView(root);
                UIImage *img = AHRRemoteIcon();
                if (iv && img) {
                    iv.image = img;
                    iv.contentMode = UIViewContentModeScaleAspectFit;
                    iv.hidden = NO;
                }
            }
        }
    } @catch (__unused NSException *e) {}
    return cell;
}

- (void)collectionView:(id)cv didSelectItemAtIndexPath:(NSIndexPath *)ip {
    @try {
        NSArray *arr = self.chatPanelModelArray;
        long long idx = ip.item;
        if ([self respondsToSelector:@selector(realItemIndexFromIndexPath:)])
            idx = ((long long(*)(id, SEL, id))objc_msgSend)(self, @selector(realItemIndexFromIndexPath:), ip);
        if (idx >= 0 && idx < (long long)arr.count) {
            id m = arr[idx];
            NSString *label = [m valueForKey:@"labelText"];
            if (AHRIsOurPanelLabel(label)) {
                id block = [m valueForKey:@"didSelectedAction"];
                if (block) ((void(^)(void))block)();
                return;
            }
        }
    } @catch (__unused NSException *e) {}
    %orig;
}

%end
