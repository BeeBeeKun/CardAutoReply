// ============================================================================
//  CardAutoReply 设置界面（AHRCardAutoReplyEditor） — iOS 26 液态玻璃风
//  包含：卡片规则列表、卡片规则编辑器、卡片外壳样式选择、聊天图片提取选择器
// ============================================================================

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <sqlite3.h>

#import "CardAutoReply.h"

#pragma mark - 视觉工具

static UIColor *AHRAccent(void) {           // 主题渐变的代表色
    return [UIColor colorWithRed:0.98 green:0.22 blue:0.42 alpha:1.0];
}
static UIColor *AHRAccent2(void) {
    return [UIColor colorWithRed:0.60 green:0.18 blue:0.92 alpha:1.0];
}

// 液态玻璃背景（iOS 26 UIGlassEffect；老系统降级为 UIBlurEffect）
static UIVisualEffectView *AHRGlassView(void) {
    UIVisualEffect *fx = nil;
    Class glass = objc_getClass("UIGlassEffect");
    if (glass) {
        @try { fx = [[glass alloc] init]; } @catch (__unused NSException *e) {}
    }
    if (!fx) fx = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    UIVisualEffectView *v = [[UIVisualEffectView alloc] initWithEffect:fx];
    v.layer.cornerRadius = 22;
    v.layer.cornerCurve  = kCACornerCurveContinuous;
    v.clipsToBounds = YES;
    return v;
}

static void AHRRoundContinuous(UIView *v, CGFloat r) {
    v.layer.cornerRadius = r;
    v.layer.cornerCurve  = kCACornerCurveContinuous;
    v.clipsToBounds = YES;
}

// SF Symbol（带回退）
static UIImage *AHRSymbol(NSString *name, CGFloat size) {
    if (![UIImage respondsToSelector:@selector(systemImageNamed:)]) return nil;
    UIImage *img = [UIImage systemImageNamed:name];
    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *cfg =
            [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold];
        img = [img imageByApplyingSymbolConfiguration:cfg] ?: img;
    }
    return img;
}

#pragma mark - 图片缓存与异步加载

@implementation AHRChatImageItem
@end

static NSCache *AHRImageCache(void) {
    static NSCache *cache = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 120;
    });
    return cache;
}

static void AHRAsyncLoadImage(NSString *urlOrPath, void (^completion)(UIImage *img)) {
    if (!urlOrPath.length) {
        if (completion) completion(nil);
        return;
    }

    UIImage *cached = [AHRImageCache() objectForKey:urlOrPath];
    if (cached) {
        if (completion) completion(cached);
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        UIImage *img = nil;
        if ([urlOrPath hasPrefix:@"/"] && [[NSFileManager defaultManager] fileExistsAtPath:urlOrPath]) {
            img = [UIImage imageWithContentsOfFile:urlOrPath];
        } else if ([urlOrPath hasPrefix:@"http://"] || [urlOrPath hasPrefix:@"https://"]) {
            NSURL *u = [NSURL URLWithString:urlOrPath];
            if (u) {
                NSData *data = [NSData dataWithContentsOfURL:u];
                if (data.length) img = [UIImage imageWithData:data];
            }
        }
        if (img) [AHRImageCache() setObject:img forKey:urlOrPath];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(img);
        });
    });
}

#pragma mark - 本地数据库图片提取

NSArray<AHRChatImageItem *> *AHRGetChatImages(NSString *targetCid) {
    NSMutableArray<AHRChatImageItem *> *items = [NSMutableArray array];
    NSMutableSet<NSString *> *seenUrls = [NSMutableSet set];

    NSString *docDir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    if (!docDir.length) return @[];

    NSString *peerUid = @"";
    if (targetCid.length) {
        NSArray *parts = [targetCid componentsSeparatedByString:@":"];
        if (parts.count >= 4) {
            peerUid = parts[2];
        } else if (parts.count >= 3) {
            peerUid = parts[1];
        }
    }

    NSFileManager *fm = [NSFileManager defaultManager];

    // 1. 扫描 AWEIMRoot/attachment/*/attachment.db
    NSString *attRoot = [docDir stringByAppendingPathComponent:@"AWEIMRoot/attachment"];
    NSArray *attSubdirs = [fm contentsOfDirectoryAtPath:attRoot error:nil];
    for (NSString *sub in attSubdirs) {
        NSString *userDir = [attRoot stringByAppendingPathComponent:sub];
        NSString *dbPath = [userDir stringByAppendingPathComponent:@"attachment.db"];
        if (![fm fileExistsAtPath:dbPath]) continue;

        sqlite3 *db = NULL;
        if (sqlite3_open_v2(dbPath.UTF8String, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK) {
            const char *sql = "SELECT file_path, remote_url, file_mod_time FROM IM_MESSAGE_ATTACHMENT "
                              "WHERE (? = '' OR con_id = ? OR con_id LIKE ? OR (? != '' AND con_id LIKE ?)) "
                              "ORDER BY file_mod_time DESC LIMIT 80";
            sqlite3_stmt *stmt = NULL;
            if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK) {
                NSString *likeCid = targetCid.length ? [NSString stringWithFormat:@"%%%@%%", targetCid] : @"";
                NSString *likeUid = peerUid.length ? [NSString stringWithFormat:@"%%%@%%", peerUid] : @"";
                sqlite3_bind_text(stmt, 1, targetCid ? targetCid.UTF8String : "", -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(stmt, 2, targetCid ? targetCid.UTF8String : "", -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(stmt, 3, likeCid.UTF8String, -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(stmt, 4, peerUid.UTF8String, -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(stmt, 5, likeUid.UTF8String, -1, SQLITE_TRANSIENT);

                while (sqlite3_step(stmt) == SQLITE_ROW) {
                    const char *fpathC = (const char *)sqlite3_column_text(stmt, 0);
                    const char *rurlC  = (const char *)sqlite3_column_text(stmt, 1);
                    double modTime     = sqlite3_column_double(stmt, 2);

                    NSString *url = nil;
                    if (rurlC) {
                        NSString *rurlStr = [NSString stringWithUTF8String:rurlC];
                        NSData *d = [rurlStr dataUsingEncoding:NSUTF8StringEncoding];
                        if (d) {
                            id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
                            if ([obj isKindOfClass:[NSDictionary class]]) {
                                NSArray *uList = obj[@"url_list"];
                                if ([uList isKindOfClass:[NSArray class]] && uList.count > 0) {
                                    url = uList.firstObject;
                                }
                            }
                        }
                    }

                    if (url.length && ![seenUrls containsObject:url]) {
                        [seenUrls addObject:url];
                        AHRChatImageItem *item = [[AHRChatImageItem alloc] init];
                        item.url = url;
                        item.timestamp = modTime;
                        if (fpathC) {
                            NSString *relPath = [NSString stringWithUTF8String:fpathC];
                            item.localPath = [userDir stringByAppendingPathComponent:relPath];
                        }
                        [items addObject:item];
                    }
                }
                sqlite3_finalize(stmt);
            }
            sqlite3_close(db);
        }
    }

    // 2. 扫描 TIMXSDKWorkplace/ChatFiles/*/message_*.sqlite
    NSString *timRoot = [docDir stringByAppendingPathComponent:@"TIMXSDKWorkplace/ChatFiles"];
    NSArray *timSubdirs = [fm contentsOfDirectoryAtPath:timRoot error:nil];
    for (NSString *sub in timSubdirs) {
        NSString *userDir = [timRoot stringByAppendingPathComponent:sub];
        NSArray *files = [fm contentsOfDirectoryAtPath:userDir error:nil];
        for (NSString *fn in files) {
            if (![fn hasPrefix:@"message_"] || ![fn hasSuffix:@".sqlite"]) continue;
            NSString *dbPath = [userDir stringByAppendingPathComponent:fn];

            sqlite3 *db = NULL;
            if (sqlite3_open_v2(dbPath.UTF8String, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK) {
                const char *sql = "SELECT identifier, content, localCreatedAt FROM TIMMessageORM "
                                  "WHERE type IN (2, 27) "
                                  "AND (? = '' OR belongingConversationIdentifier = ? OR belongingConversationIdentifier LIKE ? OR (? != '' AND belongingConversationIdentifier LIKE ?)) "
                                  "ORDER BY localCreatedAt DESC LIMIT 80";
                sqlite3_stmt *stmt = NULL;
                if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK) {
                    NSString *likeCid = targetCid.length ? [NSString stringWithFormat:@"%%%@%%", targetCid] : @"";
                    NSString *likeUid = peerUid.length ? [NSString stringWithFormat:@"%%%@%%", peerUid] : @"";
                    sqlite3_bind_text(stmt, 1, targetCid ? targetCid.UTF8String : "", -1, SQLITE_TRANSIENT);
                    sqlite3_bind_text(stmt, 2, targetCid ? targetCid.UTF8String : "", -1, SQLITE_TRANSIENT);
                    sqlite3_bind_text(stmt, 3, likeCid.UTF8String, -1, SQLITE_TRANSIENT);
                    sqlite3_bind_text(stmt, 4, peerUid.UTF8String, -1, SQLITE_TRANSIENT);
                    sqlite3_bind_text(stmt, 5, likeUid.UTF8String, -1, SQLITE_TRANSIENT);

                    while (sqlite3_step(stmt) == SQLITE_ROW) {
                        const char *contentC = (const char *)sqlite3_column_text(stmt, 1);
                        double created       = sqlite3_column_double(stmt, 2);

                        if (contentC) {
                            NSString *contentStr = [NSString stringWithUTF8String:contentC];
                            NSData *d = [contentStr dataUsingEncoding:NSUTF8StringEncoding];
                            if (d) {
                                id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
                                if ([obj isKindOfClass:[NSDictionary class]]) {
                                    NSDictionary *res = obj[@"resource_url"];
                                    NSArray *uList = res[@"large_url_list"] ?: res[@"origin_url_list"] ?: res[@"medium_url_list"] ?: res[@"thumb_url_list"];
                                    if ([uList isKindOfClass:[NSArray class]] && uList.count > 0) {
                                        NSString *url = uList.firstObject;
                                        if (url.length && ![seenUrls containsObject:url]) {
                                            [seenUrls addObject:url];
                                            AHRChatImageItem *item = [[AHRChatImageItem alloc] init];
                                            item.url = url;
                                            item.timestamp = created;
                                            [items addObject:item];
                                        }
                                    }
                                }
                            }
                        }
                    }
                    sqlite3_finalize(stmt);
                }
                sqlite3_close(db);
            }
        }
    }

    // 若指定会话未匹配到任何图片，则自动回退获取全局最近图片
    if (items.count == 0 && targetCid.length > 0) {
        return AHRGetChatImages(@"");
    }

    [items sortUsingComparator:^NSComparisonResult(AHRChatImageItem *a, AHRChatImageItem *b) {
        if (a.timestamp > b.timestamp) return NSOrderedAscending;
        if (a.timestamp < b.timestamp) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    return items;
}

#pragma mark - 聊天图片选取弹窗

@interface AHRChatImagePickerCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@end

@implementation AHRChatImagePickerCell
- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        AHRRoundContinuous(self.contentView, 14);
        self.contentView.clipsToBounds = YES;
        if (@available(iOS 13.0, *)) {
            self.contentView.backgroundColor = [UIColor secondarySystemFillColor];
        } else {
            self.contentView.backgroundColor = [UIColor colorWithWhite:0.9 alpha:1.0];
        }
        self.imageView = [[UIImageView alloc] initWithFrame:self.contentView.bounds];
        self.imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.imageView.contentMode = UIViewContentModeScaleAspectFill;
        self.imageView.clipsToBounds = YES;
        [self.contentView addSubview:self.imageView];

        if (@available(iOS 13.0, *)) {
            self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        } else {
            self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
        }
        self.spinner.center = CGPointMake(frame.size.width / 2.0, frame.size.height / 2.0);
        self.spinner.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                                        UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        self.spinner.hidesWhenStopped = YES;
        [self.contentView addSubview:self.spinner];
    }
    return self;
}
@end

@interface AHRChatImagePickerViewController : UIViewController <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@property (nonatomic, copy) NSArray<AHRChatImageItem *> *items;
@property (nonatomic, copy) void (^onSelect)(AHRChatImageItem *item);
@property (nonatomic, strong) UICollectionView *collectionView;
@end

@implementation AHRChatImagePickerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [NSString stringWithFormat:@"选择聊天图片 (%lu张)", (unsigned long)self.items.count];
    if (@available(iOS 13.0, *)) {
        self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    } else {
        self.view.backgroundColor = [UIColor whiteColor];
    }

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"取消"
        style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.navigationItem.leftBarButtonItem.tintColor = AHRAccent();

    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.minimumInteritemSpacing = 10;
    layout.minimumLineSpacing = 10;
    layout.sectionInset = UIEdgeInsetsMake(14, 14, 14, 14);

    self.collectionView = [[UICollectionView alloc] initWithFrame:self.view.bounds collectionViewLayout:layout];
    self.collectionView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.collectionView.backgroundColor = [UIColor clearColor];
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    self.collectionView.alwaysBounceVertical = YES;
    [self.collectionView registerClass:[AHRChatImagePickerCell class] forCellWithReuseIdentifier:@"ImageCell"];
    [self.view addSubview:self.collectionView];
}

- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)section {
    return self.items.count;
}

- (CGSize)collectionView:(UICollectionView *)cv layout:(UICollectionViewLayout *)l sizeForItemAtIndexPath:(NSIndexPath *)ip {
    CGFloat totalW = self.view.bounds.size.width;
    CGFloat pad = 14 * 2 + 10 * 2;
    CGFloat itemW = floor((totalW - pad) / 3.0);
    return CGSizeMake(itemW, itemW);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip {
    AHRChatImagePickerCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"ImageCell" forIndexPath:ip];
    AHRChatImageItem *item = self.items[ip.item];
    cell.imageView.image = nil;
    [cell.spinner startAnimating];

    NSString *loadKey = item.localPath.length ? item.localPath : item.url;
    AHRAsyncLoadImage(loadKey, ^(UIImage *img) {
        [cell.spinner stopAnimating];
        if (img) {
            cell.imageView.image = img;
            item.cachedImage = img;
        }
    });
    return cell;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip {
    [cv deselectItemAtIndexPath:ip animated:YES];
    AHRChatImageItem *item = self.items[ip.item];
    if (self.onSelect) {
        self.onSelect(item);
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

#pragma mark - 单条卡片规则编辑页（带实时预览）

@interface AHRRuleEditViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) NSMutableDictionary *rule;
@property (nonatomic, copy)   void (^onSave)(NSMutableDictionary *rule);
@property (nonatomic, copy)   void (^onDelete)(void);
@property (nonatomic, strong) NSMutableDictionary<NSString *, UITextField *> *fields;
@property (nonatomic, strong) UILabel *pvTitle, *pvDesc, *pvHost;
@property (nonatomic, strong) UIImageView *pvCover;
@property (nonatomic, strong) UISegmentedControl *matchSeg;
@property (nonatomic, copy)   NSString *currentShell;
@property (nonatomic, strong) UIButton *shellBtn;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, weak)   UITextField *activeField;
@end

@implementation AHRRuleEditViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"编辑卡片";
    self.fields = [NSMutableDictionary dictionary];
    self.currentShell = self.rule[kR_shell] ?: kAHRShellDuoshan;
    if (@available(iOS 13.0, *)) self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    else self.view.backgroundColor = [UIColor whiteColor];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
            target:self action:@selector(save)];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
            target:self action:@selector(cancel)];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.scroll = scroll;
    [self.view addSubview:scroll];

    // 键盘避让
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kbWillChange:)
        name:UIKeyboardWillChangeFrameNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kbWillHide:)
        name:UIKeyboardWillHideNotification object:nil];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 18;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:20],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-18],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-24],
    ]];

    [stack addArrangedSubview:[self buildPreviewCard]];

    // 外壳样式选择
    [stack addArrangedSubview:[self buildShellRow]];

    // 字段配置
    [stack addArrangedSubview:[self fieldRowKey:kR_keyword icon:@"number" title:@"关键词" placeholder:@"多个词用，、,分隔｜留空=默认兜底" keyboard:UIKeyboardTypeDefault]];
    [stack addArrangedSubview:[self matchModeRow]];
    [stack addArrangedSubview:[self fieldRowKey:kR_title   icon:@"textformat" title:@"标题" placeholder:@"留空默认: 点击领取资料" keyboard:UIKeyboardTypeDefault]];
    [stack addArrangedSubview:[self fieldRowKey:kR_desc    icon:@"text.alignleft" title:@"描述" placeholder:@"留空默认: 已认证" keyboard:UIKeyboardTypeDefault]];
    
    // 封面图（支持从当前聊天直接点选图片）
    [stack addArrangedSubview:[self buildCoverRow]];

    [stack addArrangedSubview:[self fieldRowKey:kR_link    icon:@"link" title:@"跳转链接" placeholder:@"微信获客助手/外链/aweme:// (自动转免风险内嵌)" keyboard:UIKeyboardTypeURL]];

    UIButton *testBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [testBtn setTitle:@"🚀 发送此卡片到当前聊天" forState:UIControlStateNormal];
    [testBtn setTitleColor:AHRAccent() forState:UIControlStateNormal];
    testBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [testBtn addTarget:self action:@selector(testSendCurrentCard) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:testBtn];

    if (self.onDelete) {
        UIButton *del = [UIButton buttonWithType:UIButtonTypeSystem];
        [del setTitle:@"删除此规则" forState:UIControlStateNormal];
        [del setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
        del.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        [del addTarget:self action:@selector(deleteRule) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:del];
    }
    [self refreshPreview];
}

- (UIView *)buildPreviewCard {
    UIVisualEffectView *glass = AHRGlassView();
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [glass.heightAnchor constraintEqualToConstant:100].active = YES;

    UIView *content = glass.contentView;

    self.pvCover = [[UIImageView alloc] init];
    self.pvCover.translatesAutoresizingMaskIntoConstraints = NO;
    self.pvCover.contentMode = UIViewContentModeScaleAspectFill;
    self.pvCover.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.18];
    self.pvCover.image = AHRSymbol(@"photo", 22);
    self.pvCover.tintColor = [UIColor colorWithWhite:1 alpha:0.7];
    AHRRoundContinuous(self.pvCover, 14);
    [content addSubview:self.pvCover];

    self.pvTitle = [[UILabel alloc] init];
    self.pvTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.pvTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    self.pvTitle.textColor = [UIColor labelColor];
    self.pvTitle.numberOfLines = 1;

    self.pvDesc = [[UILabel alloc] init];
    self.pvDesc.translatesAutoresizingMaskIntoConstraints = NO;
    self.pvDesc.font = [UIFont systemFontOfSize:13];
    self.pvDesc.textColor = [UIColor secondaryLabelColor];
    self.pvDesc.numberOfLines = 2;

    self.pvHost = [[UILabel alloc] init];
    self.pvHost.translatesAutoresizingMaskIntoConstraints = NO;
    self.pvHost.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    self.pvHost.textColor = [UIColor tertiaryLabelColor];

    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[self.pvTitle, self.pvDesc, self.pvHost]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    texts.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:texts];

    [NSLayoutConstraint activateConstraints:@[
        [self.pvCover.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],
        [self.pvCover.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [self.pvCover.widthAnchor constraintEqualToConstant:66],
        [self.pvCover.heightAnchor constraintEqualToConstant:66],
        [texts.leadingAnchor constraintEqualToAnchor:self.pvCover.trailingAnchor constant:14],
        [texts.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
        [texts.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
    ]];
    return glass;
}

- (UIView *)buildShellRow {
    UIView *card = [[UIView alloc] init];
    if (@available(iOS 13.0, *)) card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    else card.backgroundColor = [UIColor whiteColor];
    AHRRoundContinuous(card, 16);
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *iconV = [[UIImageView alloc] initWithImage:AHRSymbol(@"square.stack.3d.up.fill", 15)];
    iconV.translatesAutoresizingMaskIntoConstraints = NO;
    iconV.tintColor = AHRAccent();

    UILabel *lab = [[UILabel alloc] init];
    lab.text = @"外壳样式";
    lab.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    lab.textColor = [UIColor labelColor];
    lab.translatesAutoresizingMaskIntoConstraints = NO;

    self.shellBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.shellBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self updateShellButtonTitle];
    self.shellBtn.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [self.shellBtn setTitleColor:AHRAccent() forState:UIControlStateNormal];
    self.shellBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    [self.shellBtn addTarget:self action:@selector(selectShellTapped) forControlEvents:UIControlEventTouchUpInside];

    [card addSubview:iconV];
    [card addSubview:lab];
    [card addSubview:self.shellBtn];

    [NSLayoutConstraint activateConstraints:@[
        [card.heightAnchor constraintEqualToConstant:58],
        [iconV.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [iconV.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [iconV.widthAnchor constraintEqualToConstant:22],
        [iconV.heightAnchor constraintEqualToConstant:22],
        [lab.leadingAnchor constraintEqualToAnchor:iconV.trailingAnchor constant:12],
        [lab.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [self.shellBtn.leadingAnchor constraintGreaterThanOrEqualToAnchor:lab.trailingAnchor constant:10],
        [self.shellBtn.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [self.shellBtn.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
    ]];
    return card;
}

- (void)updateShellButtonTitle {
    NSString *name = @"多闪 (推荐·免风控) ▾";
    if ([self.currentShell isEqualToString:kAHRShellLink]) name = @"网页链接 (标准H5) ▾";
    else if ([self.currentShell isEqualToString:kAHRShellQishui]) name = @"汽水音乐 ▾";
    else if ([self.currentShell isEqualToString:kAHRShellDoubao]) name = @"豆包 ▾";
    else if ([self.currentShell isEqualToString:kAHRShellToutiao]) name = @"今日头条 ▾";
    [self.shellBtn setTitle:name forState:UIControlStateNormal];
}

- (void)selectShellTapped {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"选择卡片外壳样式"
        message:@"不同外壳展示不同的软件标识与免拦截通道"
        preferredStyle:UIAlertControllerStyleActionSheet];

    NSArray *options = @[
        @{ @"id": kAHRShellDuoshan, @"name": @"多闪 (免风控·最稳推荐)" },
        @{ @"id": kAHRShellLink,    @"name": @"网页链接 (标准H5)" },
        @{ @"id": kAHRShellQishui,  @"name": @"汽水音乐 (音乐外壳)" },
        @{ @"id": kAHRShellDoubao,  @"name": @"豆包 (AI助手外壳)" },
        @{ @"id": kAHRShellToutiao, @"name": @"今日头条 (新闻资讯外壳)" },
    ];

    for (NSDictionary *opt in options) {
        NSString *optId = opt[@"id"];
        NSString *title = opt[@"name"];
        if ([optId isEqualToString:self.currentShell]) {
            title = [@"✓ " stringByAppendingString:title];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            self.currentShell = optId;
            self.rule[kR_shell] = optId;
            [self updateShellButtonTitle];
            [self refreshPreview];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.shellBtn;
        sheet.popoverPresentationController.sourceRect = self.shellBtn.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (UIView *)buildCoverRow {
    UIView *card = [[UIView alloc] init];
    if (@available(iOS 13.0, *)) card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    else card.backgroundColor = [UIColor whiteColor];
    AHRRoundContinuous(card, 16);
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *iconV = [[UIImageView alloc] initWithImage:AHRSymbol(@"photo", 15)];
    iconV.translatesAutoresizingMaskIntoConstraints = NO;
    iconV.tintColor = AHRAccent();

    UILabel *lab = [[UILabel alloc] init];
    lab.text = @"封面图片";
    lab.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    lab.textColor = [UIColor secondaryLabelColor];
    lab.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *pickBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [pickBtn setTitle:@"📷 从当前聊天选取" forState:UIControlStateNormal];
    [pickBtn setTitleColor:AHRAccent() forState:UIControlStateNormal];
    pickBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    pickBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [pickBtn addTarget:self action:@selector(openImagePicker) forControlEvents:UIControlEventTouchUpInside];

    UIView *headerLine = [[UIView alloc] init];
    headerLine.translatesAutoresizingMaskIntoConstraints = NO;
    [headerLine addSubview:lab];
    [headerLine addSubview:pickBtn];
    [NSLayoutConstraint activateConstraints:@[
        [lab.leadingAnchor constraintEqualToAnchor:headerLine.leadingAnchor],
        [lab.centerYAnchor constraintEqualToAnchor:headerLine.centerYAnchor],
        [pickBtn.trailingAnchor constraintEqualToAnchor:headerLine.trailingAnchor],
        [pickBtn.centerYAnchor constraintEqualToAnchor:headerLine.centerYAnchor],
        [headerLine.heightAnchor constraintEqualToConstant:24],
    ]];

    UITextField *tf = [[UITextField alloc] init];
    tf.placeholder = @"留空使用默认图片，或点击右上角选取聊天图片";
    tf.text = self.rule[kR_cover] ?: @"";
    tf.font = [UIFont systemFontOfSize:15];
    tf.textColor = [UIColor labelColor];
    tf.keyboardType = UIKeyboardTypeURL;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.delegate = self;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    [tf addTarget:self action:@selector(fieldChanged:) forControlEvents:UIControlEventEditingChanged];
    self.fields[kR_cover] = tf;

    UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[headerLine, tf]];
    right.axis = UILayoutConstraintAxisVertical;
    right.spacing = 3;
    right.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:iconV];
    [card addSubview:right];
    [NSLayoutConstraint activateConstraints:@[
        [card.heightAnchor constraintGreaterThanOrEqualToConstant:68],
        [iconV.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [iconV.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [iconV.widthAnchor constraintEqualToConstant:22],
        [iconV.heightAnchor constraintEqualToConstant:22],
        [right.leadingAnchor constraintEqualToAnchor:iconV.trailingAnchor constant:12],
        [right.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [right.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [right.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
    ]];
    return card;
}

- (void)openImagePicker {
    NSString *cid = AHRGetActiveConversationID();
    NSArray<AHRChatImageItem *> *images = AHRGetChatImages(cid);
    if (images.count == 0) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"未找到聊天图片"
            message:@"未在当前私信聊天中检测到已发送或接收的图片。\n\n提示：您可以在聊天中先发送一张图片作为素材，然后再次点击此按钮即可直接选取！"
            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    AHRChatImagePickerViewController *picker = [[AHRChatImagePickerViewController alloc] init];
    picker.items = images;
    __weak typeof(self) ws = self;
    picker.onSelect = ^(AHRChatImageItem *item) {
        ws.fields[kR_cover].text = item.url;
        if (item.cachedImage) {
            ws.pvCover.image = item.cachedImage;
        }
        [ws refreshPreview];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

// 单个输入行：图标 + 标题 + 输入框，整体一张圆角玻璃
- (UIView *)fieldRowKey:(NSString *)key icon:(NSString *)icon title:(NSString *)title
            placeholder:(NSString *)ph keyboard:(UIKeyboardType)kb {
    UIView *card = [[UIView alloc] init];
    if (@available(iOS 13.0, *)) card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    else card.backgroundColor = [UIColor whiteColor];
    AHRRoundContinuous(card, 16);
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *iconV = [[UIImageView alloc] initWithImage:AHRSymbol(icon, 15)];
    iconV.translatesAutoresizingMaskIntoConstraints = NO;
    iconV.tintColor = AHRAccent();
    iconV.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *lab = [[UILabel alloc] init];
    lab.text = title;
    lab.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    lab.textColor = [UIColor secondaryLabelColor];
    lab.translatesAutoresizingMaskIntoConstraints = NO;

    UITextField *tf = [[UITextField alloc] init];
    tf.placeholder = ph;
    tf.text = self.rule[key] ?: @"";
    tf.font = [UIFont systemFontOfSize:16];
    tf.textColor = [UIColor labelColor];
    tf.keyboardType = kb;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.delegate = self;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    [tf addTarget:self action:@selector(fieldChanged:) forControlEvents:UIControlEventEditingChanged];
    self.fields[key] = tf;

    UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[lab, tf]];
    right.axis = UILayoutConstraintAxisVertical;
    right.spacing = 2;
    right.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:iconV];
    [card addSubview:right];
    [NSLayoutConstraint activateConstraints:@[
        [card.heightAnchor constraintGreaterThanOrEqualToConstant:62],
        [iconV.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [iconV.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [iconV.widthAnchor constraintEqualToConstant:22],
        [iconV.heightAnchor constraintEqualToConstant:22],
        [right.leadingAnchor constraintEqualToAnchor:iconV.trailingAnchor constant:12],
        [right.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [right.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [right.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
    ]];
    return card;
}

- (UIView *)matchModeRow {
    UIView *card = [[UIView alloc] init];
    if (@available(iOS 13.0, *)) card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    else card.backgroundColor = [UIColor whiteColor];
    AHRRoundContinuous(card, 16);
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *iconV = [[UIImageView alloc] initWithImage:AHRSymbol(@"scope", 15)];
    iconV.translatesAutoresizingMaskIntoConstraints = NO;
    iconV.tintColor = AHRAccent();

    UILabel *lab = [[UILabel alloc] init];
    lab.text = @"匹配方式";
    lab.font = [UIFont systemFontOfSize:15];
    lab.textColor = [UIColor labelColor];
    lab.translatesAutoresizingMaskIntoConstraints = NO;
    [lab setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    self.matchSeg = [[UISegmentedControl alloc] initWithItems:@[@"模糊", @"精准"]];
    self.matchSeg.selectedSegmentIndex = [self.rule[kR_exact] boolValue] ? 1 : 0;
    self.matchSeg.selectedSegmentTintColor = AHRAccent();
    self.matchSeg.translatesAutoresizingMaskIntoConstraints = NO;
    [self.matchSeg setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];

    [card addSubview:iconV];
    [card addSubview:lab];
    [card addSubview:self.matchSeg];
    [NSLayoutConstraint activateConstraints:@[
        [card.heightAnchor constraintEqualToConstant:58],
        [iconV.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [iconV.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [iconV.widthAnchor constraintEqualToConstant:22],
        [iconV.heightAnchor constraintEqualToConstant:22],
        [lab.leadingAnchor constraintEqualToAnchor:iconV.trailingAnchor constant:12],
        [lab.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [self.matchSeg.leadingAnchor constraintGreaterThanOrEqualToAnchor:lab.trailingAnchor constant:12],
        [self.matchSeg.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [self.matchSeg.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [self.matchSeg.widthAnchor constraintEqualToConstant:140],
    ]];
    return card;
}

- (void)fieldChanged:(UITextField *)tf { [self refreshPreview]; }

- (NSString *)hostFromURL:(NSString *)s {
    NSURL *u = [NSURL URLWithString:s ?: @""];
    return u.host ?: (s.length ? s : @"未设置链接");
}

- (void)refreshPreview {
    NSString *t = self.fields[kR_title].text;
    NSString *d = self.fields[kR_desc].text;
    NSString *l = self.fields[kR_link].text;
    NSString *c = self.fields[kR_cover].text;
    self.pvTitle.text = t.length ? t : @"卡片标题";
    self.pvDesc.text  = d.length ? d : @"卡片描述会显示在这里";

    NSString *sName = @"多闪";
    if ([self.currentShell isEqualToString:kAHRShellLink]) sName = @"网页链接";
    else if ([self.currentShell isEqualToString:kAHRShellQishui]) sName = @"汽水音乐";
    else if ([self.currentShell isEqualToString:kAHRShellDoubao]) sName = @"豆包";
    else if ([self.currentShell isEqualToString:kAHRShellToutiao]) sName = @"今日头条";

    self.pvHost.text  = [NSString stringWithFormat:@"🏷️ 外壳: %@ ｜ 🔗 %@", sName, [self hostFromURL:l]];

    if (c.length) {
        __weak typeof(self) ws = self;
        AHRAsyncLoadImage(c, ^(UIImage *img) {
            if (img) ws.pvCover.image = img;
        });
    } else {
        self.pvCover.image = AHRSymbol(@"photo", 22);
    }
}

- (void)save {
    for (NSString *k in self.fields) self.rule[k] = self.fields[k].text ?: @"";
    self.rule[kR_exact] = @(self.matchSeg.selectedSegmentIndex == 1);
    self.rule[kR_shell] = self.currentShell ?: kAHRShellDuoshan;
    if (self.onSave) self.onSave(self.rule);
    [self.navigationController popViewControllerAnimated:YES];
}
- (void)cancel { [self.navigationController popViewControllerAnimated:YES]; }
- (void)deleteRule {
    if (self.onDelete) self.onDelete();
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)testSendCurrentCard {
    NSString *cid = AHRGetActiveConversationID();
    if (!cid || cid.length == 0) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"未检测到当前会话"
            message:@"请先在任一私信聊天中打开设置，插件才能捕获到会话ID并直接测试发送。" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    for (NSString *k in self.fields) {
        self.rule[k] = self.fields[k].text ?: @"";
    }
    self.rule[kR_shell] = self.currentShell ?: kAHRShellDuoshan;
    AHRSendCard(cid, self.rule);
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"已调用发送"
        message:[NSString stringWithFormat:@"已向会话 %@ 尝试发送该卡片！请返回聊天查看。", cid] preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (BOOL)textFieldShouldReturn:(UITextField *)tf { [tf resignFirstResponder]; return YES; }
- (void)textFieldDidBeginEditing:(UITextField *)tf {
    self.activeField = tf;
    dispatch_async(dispatch_get_main_queue(), ^{ [self scrollActiveFieldVisible]; });
}

#pragma mark 键盘避让

- (void)kbWillChange:(NSNotification *)n {
    CGRect endF = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect endInView = [self.view convertRect:endF fromView:nil];
    CGFloat overlap = CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(endInView);
    CGFloat safeBottom = 0;
    if (@available(iOS 11.0, *)) safeBottom = self.view.safeAreaInsets.bottom;
    CGFloat bottom = MAX(0, overlap - safeBottom);

    UIEdgeInsets ins = self.scroll.contentInset;
    ins.bottom = bottom;
    self.scroll.contentInset = ins;
    UIEdgeInsets si = self.scroll.verticalScrollIndicatorInsets;
    si.bottom = bottom;
    self.scroll.verticalScrollIndicatorInsets = si;

    [self scrollActiveFieldVisible];
}

- (void)kbWillHide:(NSNotification *)n {
    UIEdgeInsets ins = self.scroll.contentInset;
    ins.bottom = 0;
    self.scroll.contentInset = ins;
    UIEdgeInsets si = self.scroll.verticalScrollIndicatorInsets;
    si.bottom = 0;
    self.scroll.verticalScrollIndicatorInsets = si;
}

- (void)scrollActiveFieldVisible {
    if (!self.activeField) return;
    UIView *card = self.activeField.superview.superview;
    if (!card) card = self.activeField;
    CGRect r = [self.scroll convertRect:card.bounds fromView:card];
    r = CGRectInset(r, 0, -16);
    [self.scroll scrollRectToVisible:r animated:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

#pragma mark - 规则列表主页

@interface AHRCardAutoReplyEditor ()
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *rules;
@end

static UIViewController *AHRTopVC(void);

@implementation AHRCardAutoReplyEditor

- (instancetype)init {
    if (@available(iOS 13.0, *)) return [super initWithStyle:UITableViewStyleInsetGrouped];
    return [super initWithStyle:UITableViewStyleGrouped];
}

+ (void)present {
    UIViewController *top = AHRTopVC();
    if (!top) return;
    UIViewController *check = top;
    if ([check isKindOfClass:[UINavigationController class]])
        check = [(UINavigationController *)check topViewController];
    if ([check isKindOfClass:[AHRCardAutoReplyEditor class]]) return;

    AHRCardAutoReplyEditor *editor = [[AHRCardAutoReplyEditor alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:editor];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    if (@available(iOS 13.0, *)) nav.navigationBar.prefersLargeTitles = YES;
    [top presentViewController:nav animated:YES completion:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"自动回复卡片";
    if (@available(iOS 11.0, *)) self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.rules = [AHRStore rules];

    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithTitle:@"完成"
        style:UIBarButtonItemStyleDone target:self action:@selector(dismissSelf)];
    done.tintColor = AHRAccent();
    self.navigationItem.leftBarButtonItem = done;
    UIBarButtonItem *add = [[UIBarButtonItem alloc]
        initWithImage:AHRSymbol(@"plus.circle.fill", 20) style:UIBarButtonItemStylePlain
        target:self action:@selector(addRule)];
    add.tintColor = AHRAccent();
    self.navigationItem.rightBarButtonItem = add;

    [self setupHeader];
}

- (void)setupHeader {
    CGFloat W = self.view.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, W, 150)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;

    UIVisualEffectView *glass = AHRGlassView();
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:glass];
    UIView *cv = glass.contentView;

    UIView *badge = [[UIView alloc] init];
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    AHRRoundContinuous(badge, 18);
    CAGradientLayer *g = [CAGradientLayer layer];
    g.frame = CGRectMake(0, 0, 60, 60);
    g.colors = @[(id)AHRAccent().CGColor, (id)AHRAccent2().CGColor];
    g.startPoint = CGPointMake(0,0); g.endPoint = CGPointMake(1,1);
    g.cornerRadius = 18; g.cornerCurve = kCACornerCurveContinuous;
    [badge.layer insertSublayer:g atIndex:0];
    UIImageView *bi = [[UIImageView alloc] initWithImage:AHRSymbol(@"bubble.left.and.text.bubble.right.fill", 25)];
    bi.translatesAutoresizingMaskIntoConstraints = NO;
    bi.tintColor = [UIColor whiteColor];
    [badge addSubview:bi];
    [cv addSubview:badge];

    UILabel *t = [[UILabel alloc] init];
    t.text = @"收到私信 · 自动回卡片";
    t.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    t.textColor = [UIColor labelColor];
    t.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *s = [[UILabel alloc] init];
    s.text = @"关键词可填多个（，、, 分隔），命中任一即回；未命中发默认卡片；支持选择多闪/汽水/豆包等多种外壳。";
    s.font = [UIFont systemFontOfSize:12.5];
    s.textColor = [UIColor secondaryLabelColor];
    s.numberOfLines = 0;
    s.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[t, s]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 5;
    texts.alignment = UIStackViewAlignmentLeading;
    texts.translatesAutoresizingMaskIntoConstraints = NO;
    [cv addSubview:texts];

    [NSLayoutConstraint activateConstraints:@[
        [glass.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [glass.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [glass.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [glass.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-8],
        [badge.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor constant:16],
        [badge.centerYAnchor constraintEqualToAnchor:cv.centerYAnchor],
        [badge.widthAnchor constraintEqualToConstant:60],
        [badge.heightAnchor constraintEqualToConstant:60],
        [bi.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
        [bi.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],
        [texts.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:14],
        [texts.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor constant:-16],
        [texts.centerYAnchor constraintEqualToAnchor:cv.centerYAnchor],
    ]];

    self.tableView.tableHeaderView = header;
}

- (void)dismissSelf { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)persist { [AHRStore saveRules:self.rules]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return 2; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s {
    return s == 0 ? 2 : self.rules.count + 1;
}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s {
    return s == 0 ? @"总开关" : @"卡片规则";
}
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {
    return s == 1 ? @"关键词留空的规则作为默认卡片。左滑可删除。" : nil;
}

- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 0) {
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        if (ip.row == 0) {
            c.imageView.image = AHRSymbol(@"power.circle.fill", 22);
            c.imageView.tintColor = AHRAccent();
            c.textLabel.text = @"启用自动回复卡片";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.onTintColor = AHRAccent();
            sw.on = [AHRStore enabled];
            [sw addTarget:self action:@selector(toggleEnabled:) forControlEvents:UIControlEventValueChanged];
            c.accessoryView = sw;
        } else {
            c.imageView.image = AHRSymbol(@"timer", 22);
            c.imageView.tintColor = AHRAccent();
            c.textLabel.text = @"每会话冷却";
            c.detailTextLabel.text = [NSString stringWithFormat:@"%ld 分钟", (long)[AHRStore cooldownMinutes]];
            c.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            c.selectionStyle = UITableViewCellSelectionStyleDefault;
            c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return c;
    }

    if (ip.row == (NSInteger)self.rules.count) {
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        c.imageView.image = AHRSymbol(@"plus.circle.fill", 22);
        c.imageView.tintColor = AHRAccent();
        c.textLabel.text = @"添加规则";
        c.textLabel.textColor = AHRAccent();
        c.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        return c;
    }

    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSDictionary *r = self.rules[ip.row];
    BOOL isDefault = ![r[kR_keyword] length];
    c.imageView.image = AHRSymbol(isDefault ? @"star.circle.fill" : @"number.circle.fill", 24);
    c.imageView.tintColor = isDefault ? [UIColor systemOrangeColor] : AHRAccent();
    c.textLabel.text = isDefault ? @"默认卡片" : r[kR_keyword];
    c.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];

    NSString *shell = r[kR_shell] ?: kAHRShellDuoshan;
    NSString *sName = @"多闪";
    if ([shell isEqualToString:kAHRShellLink]) sName = @"网页";
    else if ([shell isEqualToString:kAHRShellQishui]) sName = @"汽水";
    else if ([shell isEqualToString:kAHRShellDoubao]) sName = @"豆包";
    else if ([shell isEqualToString:kAHRShellToutiao]) sName = @"头条";

    NSString *title = [r[kR_title] length] ? r[kR_title] : @"（未设标题）";
    c.detailTextLabel.text = [NSString stringWithFormat:@"[%@] %@", sName, title];
    c.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return c;
}

- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [t deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 0 && ip.row == 1) { [self editCooldown]; return; }
    if (ip.section == 1) {
        if (ip.row == (NSInteger)self.rules.count) [self addRule];
        else [self editRuleAtIndex:ip.row];
    }
}

- (BOOL)tableView:(UITableView *)t canEditRowAtIndexPath:(NSIndexPath *)ip {
    return ip.section == 1 && ip.row < (NSInteger)self.rules.count;
}
- (void)tableView:(UITableView *)t commitEditingStyle:(UITableViewCellEditingStyle)style
                                 forRowAtIndexPath:(NSIndexPath *)ip {
    if (style == UITableViewCellEditingStyleDelete) {
        [self.rules removeObjectAtIndex:ip.row];
        [self persist];
        [t deleteRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

#pragma mark 交互

- (void)toggleEnabled:(UISwitch *)sw { [AHRStore setEnabled:sw.on]; }

- (void)editCooldown {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"每会话冷却"
        message:@"两次自动回复的最小间隔（分钟），0 表示不限制" preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%ld", (long)[AHRStore cooldownMinutes]];
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *x) {
            [AHRStore setCooldownMinutes:[a.textFields.firstObject.text integerValue]];
            [self.tableView reloadData];
        }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)addRule {
    NSMutableDictionary *r = [@{ kR_keyword:@"", kR_cover:@"", kR_title:@"", kR_desc:@"", kR_link:@"", kR_shell:kAHRShellDuoshan } mutableCopy];
    __weak typeof(self) ws = self;
    AHRRuleEditViewController *vc = [AHRRuleEditViewController new];
    vc.rule = r;
    vc.onSave = ^(NSMutableDictionary *saved) {
        [ws.rules addObject:saved]; [ws persist]; [ws.tableView reloadData];
    };
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)editRuleAtIndex:(NSInteger)idx {
    if (idx < 0 || idx >= (NSInteger)self.rules.count) return;
    __weak typeof(self) ws = self;
    AHRRuleEditViewController *vc = [AHRRuleEditViewController new];
    vc.rule = [self.rules[idx] mutableCopy];
    vc.onSave = ^(NSMutableDictionary *saved) {
        if (idx < (NSInteger)ws.rules.count) ws.rules[idx] = saved;
        [ws persist]; [ws.tableView reloadData];
    };
    vc.onDelete = ^{
        if (idx < (NSInteger)ws.rules.count) [ws.rules removeObjectAtIndex:idx];
        [ws persist]; [ws.tableView reloadData];
    };
    [self.navigationController pushViewController:vc animated:YES];
}

@end

#pragma mark - 单条小程序卡片规则编辑页

@interface AHRMiniAppRuleEditViewController : UIViewController <UITextFieldDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, strong) NSMutableDictionary *rule;
@property (nonatomic, copy)   void (^onSave)(NSMutableDictionary *rule);
@property (nonatomic, copy)   void (^onDelete)(void);
@property (nonatomic, strong) NSMutableDictionary<NSString *, UITextField *> *fields;
@property (nonatomic, strong) UILabel *pvTitle, *pvAppName, *pvLink;
@property (nonatomic, strong) UIImageView *pvCover;
@property (nonatomic, strong) UIButton *albumPickBtn;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, weak)   UITextField *activeField;
@end

@implementation AHRMiniAppRuleEditViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"编辑小程序卡片";
    self.fields = [NSMutableDictionary dictionary];
    if (@available(iOS 13.0, *)) self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    else self.view.backgroundColor = [UIColor whiteColor];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
            target:self action:@selector(save)];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
            target:self action:@selector(cancel)];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.scroll = scroll;
    [self.view addSubview:scroll];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kbWillChange:)
        name:UIKeyboardWillChangeFrameNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kbWillHide:)
        name:UIKeyboardWillHideNotification object:nil];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:20],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-18],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-24],
    ]];

    [stack addArrangedSubview:[self buildPreviewCard]];
    [stack addArrangedSubview:[self fieldRowKey:kMR_name    icon:@"tag.fill" title:@"规则名称" placeholder:@"必填，用于发送时选择，如: xu" keyboard:UIKeyboardTypeDefault]];
    [stack addArrangedSubview:[self fieldRowKey:kMR_link    icon:@"link" title:@"跳转链接 (jump_link)" placeholder:@"https://tcnetm1i7wl2.doubaoapps.com/app/.../con?alias=..." keyboard:UIKeyboardTypeURL]];
    [stack addArrangedSubview:[self fieldRowKey:kMR_title   icon:@"textformat" title:@"卡片标题" placeholder:@"留空默认: 点击咨询" keyboard:UIKeyboardTypeDefault]];
    [stack addArrangedSubview:[self buildCoverRow]];
    [stack addArrangedSubview:[self fieldRowKey:kMR_appId   icon:@"app.badge" title:@"小程序 AppID (选填)" placeholder:@"留空默认: ttdffea94340c22af901" keyboard:UIKeyboardTypeASCIICapable]];
    [stack addArrangedSubview:[self fieldRowKey:kMR_appName icon:@"sparkles" title:@"小程序名称 (选填)" placeholder:@"留空默认: 成长伙伴" keyboard:UIKeyboardTypeDefault]];

    UIButton *testBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [testBtn setTitle:@"🚀 发送此小程序到当前聊天" forState:UIControlStateNormal];
    [testBtn setTitleColor:AHRAccent() forState:UIControlStateNormal];
    testBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [testBtn addTarget:self action:@selector(testSendCurrentMiniApp) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:testBtn];

    if (self.onDelete) {
        UIButton *del = [UIButton buttonWithType:UIButtonTypeSystem];
        [del setTitle:@"删除此小程序规则" forState:UIControlStateNormal];
        [del setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
        del.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        [del addTarget:self action:@selector(deleteRule) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:del];
    }
    [self refreshPreview];
}

- (UIView *)buildPreviewCard {
    UIVisualEffectView *glass = AHRGlassView();
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [glass.heightAnchor constraintEqualToConstant:104].active = YES;
    UIView *content = glass.contentView;

    self.pvCover = [[UIImageView alloc] init];
    self.pvCover.translatesAutoresizingMaskIntoConstraints = NO;
    self.pvCover.contentMode = UIViewContentModeScaleAspectFill;
    self.pvCover.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.18];
    self.pvCover.image = AHRSymbol(@"app.gift.fill", 24);
    self.pvCover.tintColor = AHRAccent();
    AHRRoundContinuous(self.pvCover, 14);
    [content addSubview:self.pvCover];

    self.pvAppName = [[UILabel alloc] init];
    self.pvAppName.translatesAutoresizingMaskIntoConstraints = NO;
    self.pvAppName.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    self.pvAppName.textColor = [UIColor secondaryLabelColor];

    self.pvTitle = [[UILabel alloc] init];
    self.pvTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.pvTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    self.pvTitle.textColor = [UIColor labelColor];
    self.pvTitle.numberOfLines = 1;

    self.pvLink = [[UILabel alloc] init];
    self.pvLink.translatesAutoresizingMaskIntoConstraints = NO;
    self.pvLink.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    self.pvLink.textColor = [UIColor tertiaryLabelColor];
    self.pvLink.numberOfLines = 2;

    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[self.pvAppName, self.pvTitle, self.pvLink]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    texts.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:texts];

    [NSLayoutConstraint activateConstraints:@[
        [self.pvCover.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],
        [self.pvCover.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [self.pvCover.widthAnchor constraintEqualToConstant:66],
        [self.pvCover.heightAnchor constraintEqualToConstant:66],
        [texts.leadingAnchor constraintEqualToAnchor:self.pvCover.trailingAnchor constant:14],
        [texts.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
        [texts.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
    ]];
    return glass;
}

- (UIView *)fieldRowKey:(NSString *)key icon:(NSString *)icon title:(NSString *)title
            placeholder:(NSString *)ph keyboard:(UIKeyboardType)kb {
    UIView *card = [[UIView alloc] init];
    if (@available(iOS 13.0, *)) card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    else card.backgroundColor = [UIColor whiteColor];
    AHRRoundContinuous(card, 16);
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *iconV = [[UIImageView alloc] initWithImage:AHRSymbol(icon, 15)];
    iconV.translatesAutoresizingMaskIntoConstraints = NO;
    iconV.tintColor = AHRAccent();
    iconV.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *lab = [[UILabel alloc] init];
    lab.text = title;
    lab.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    lab.textColor = [UIColor secondaryLabelColor];
    lab.translatesAutoresizingMaskIntoConstraints = NO;

    UITextField *tf = [[UITextField alloc] init];
    tf.placeholder = ph;
    tf.text = self.rule[key] ?: @"";
    tf.font = [UIFont systemFontOfSize:15.5];
    tf.textColor = [UIColor labelColor];
    tf.keyboardType = kb;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.delegate = self;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    [tf addTarget:self action:@selector(fieldChanged:) forControlEvents:UIControlEventEditingChanged];
    self.fields[key] = tf;

    UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[lab, tf]];
    right.axis = UILayoutConstraintAxisVertical;
    right.spacing = 2;
    right.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:iconV];
    [card addSubview:right];
    [NSLayoutConstraint activateConstraints:@[
        [card.heightAnchor constraintGreaterThanOrEqualToConstant:62],
        [iconV.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [iconV.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [iconV.widthAnchor constraintEqualToConstant:22],
        [iconV.heightAnchor constraintEqualToConstant:22],
        [right.leadingAnchor constraintEqualToAnchor:iconV.trailingAnchor constant:12],
        [right.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [right.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [right.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
    ]];
    return card;
}

- (UIView *)buildCoverRow {
    UIView *card = [[UIView alloc] init];
    if (@available(iOS 13.0, *)) card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    else card.backgroundColor = [UIColor whiteColor];
    AHRRoundContinuous(card, 16);
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *iconV = [[UIImageView alloc] initWithImage:AHRSymbol(@"photo", 15)];
    iconV.translatesAutoresizingMaskIntoConstraints = NO;
    iconV.tintColor = AHRAccent();

    UILabel *lab = [[UILabel alloc] init];
    lab.text = @"封面 (选填)";
    lab.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    lab.textColor = [UIColor secondaryLabelColor];
    lab.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *albumBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [albumBtn setTitle:@"🖼️ 相册选图" forState:UIControlStateNormal];
    [albumBtn setTitleColor:AHRAccent() forState:UIControlStateNormal];
    albumBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    albumBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [albumBtn addTarget:self action:@selector(openAlbumPicker) forControlEvents:UIControlEventTouchUpInside];
    self.albumPickBtn = albumBtn;

    UIButton *pickBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [pickBtn setTitle:@"💬 聊天图片" forState:UIControlStateNormal];
    [pickBtn setTitleColor:AHRAccent2() forState:UIControlStateNormal];
    pickBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    pickBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [pickBtn addTarget:self action:@selector(openImagePicker) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *btnRow = [[UIStackView alloc] initWithArrangedSubviews:@[albumBtn, pickBtn]];
    btnRow.axis = UILayoutConstraintAxisHorizontal;
    btnRow.spacing = 10;
    btnRow.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *headerLine = [[UIView alloc] init];
    headerLine.translatesAutoresizingMaskIntoConstraints = NO;
    [headerLine addSubview:lab];
    [headerLine addSubview:btnRow];
    [NSLayoutConstraint activateConstraints:@[
        [lab.leadingAnchor constraintEqualToAnchor:headerLine.leadingAnchor],
        [lab.centerYAnchor constraintEqualToAnchor:headerLine.centerYAnchor],
        [btnRow.trailingAnchor constraintEqualToAnchor:headerLine.trailingAnchor],
        [btnRow.centerYAnchor constraintEqualToAnchor:headerLine.centerYAnchor],
        [headerLine.heightAnchor constraintEqualToConstant:24],
    ]];

    UITextField *tf = [[UITextField alloc] init];
    tf.placeholder = @"留空用默认图；选相册图片自动上传抖音CDN可复用";
    tf.text = self.rule[kMR_cover] ?: @"";
    tf.font = [UIFont systemFontOfSize:15];
    tf.textColor = [UIColor labelColor];
    tf.keyboardType = UIKeyboardTypeURL;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.delegate = self;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    [tf addTarget:self action:@selector(fieldChanged:) forControlEvents:UIControlEventEditingChanged];
    self.fields[kMR_cover] = tf;

    UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[headerLine, tf]];
    right.axis = UILayoutConstraintAxisVertical;
    right.spacing = 3;
    right.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:iconV];
    [card addSubview:right];
    [NSLayoutConstraint activateConstraints:@[
        [card.heightAnchor constraintGreaterThanOrEqualToConstant:68],
        [iconV.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [iconV.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [iconV.widthAnchor constraintEqualToConstant:22],
        [iconV.heightAnchor constraintEqualToConstant:22],
        [right.leadingAnchor constraintEqualToAnchor:iconV.trailingAnchor constant:12],
        [right.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [right.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [right.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
    ]];
    return card;
}

- (void)openAlbumPicker {
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypePhotoLibrary]) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"无法访问相册"
            message:@"当前设备或权限不允许读取系统相册。" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    picker.delegate = self;
    picker.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    UIImage *img = info[UIImagePickerControllerEditedImage] ?: info[UIImagePickerControllerOriginalImage];
    [picker dismissViewControllerAnimated:YES completion:^{
        if (!img) return;
        self.pvCover.image = img;
        self.albumPickBtn.enabled = NO;
        [self.albumPickBtn setTitle:@"⏳ 上传中..." forState:UIControlStateNormal];

        NSString *appId = [self.fields[kMR_appId].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        __weak typeof(self) ws = self;
        AHRUploadMiniAppCoverImage(img, appId, ^(NSString *url, NSError *error) {
            ws.albumPickBtn.enabled = YES;
            [ws.albumPickBtn setTitle:@"🖼️ 相册选图" forState:UIControlStateNormal];
            if (url.length > 0 && !error) {
                ws.fields[kMR_cover].text = url;
                [ws refreshPreview];
                UIAlertController *ok = [UIAlertController alertControllerWithTitle:@"封面上传成功"
                    message:@"已通过抖音 BDPShareTask 上传至官方截图 CDN 并填入封面地址，后续每次发送都将直接复用此地址（有效期约 30 天）。"
                    preferredStyle:UIAlertControllerStyleAlert];
                [ok addAction:[UIAlertAction actionWithTitle:@"好的" style:UIAlertActionStyleDefault handler:nil]];
                [ws presentViewController:ok animated:YES completion:nil];
            } else {
                UIAlertController *fail = [UIAlertController alertControllerWithTitle:@"封面上传失败"
                    message:(error.localizedDescription ?: @"请确保当前处于可联网的抖音登录状态后重试。")
                    preferredStyle:UIAlertControllerStyleAlert];
                [fail addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
                [ws presentViewController:fail animated:YES completion:nil];
            }
        });
    }];
}

- (void)openImagePicker {
    NSString *cid = AHRGetActiveConversationID();
    NSArray<AHRChatImageItem *> *images = AHRGetChatImages(cid);
    if (images.count == 0) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"未找到聊天图片"
            message:@"未在当前私信聊天中检测到已发送或接收的图片。\n\n提示：您可以在聊天中先发送一张图片作为素材，然后再次点击此按钮即可直接选取！"
            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    AHRChatImagePickerViewController *picker = [[AHRChatImagePickerViewController alloc] init];
    picker.items = images;
    __weak typeof(self) ws = self;
    picker.onSelect = ^(AHRChatImageItem *item) {
        ws.fields[kMR_cover].text = item.url;
        if (item.cachedImage) {
            ws.pvCover.image = item.cachedImage;
        }
        [ws refreshPreview];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)fieldChanged:(UITextField *)tf { [self refreshPreview]; }

- (void)refreshPreview {
    NSString *n = self.fields[kMR_name].text;
    NSString *t = self.fields[kMR_title].text;
    NSString *l = self.fields[kMR_link].text;
    NSString *a = self.fields[kMR_appName].text;
    NSString *c = self.fields[kMR_cover].text;

    self.pvAppName.text = [NSString stringWithFormat:@"🧩 %@ · 规则: %@",
                           a.length ? a : @"成长伙伴",
                           n.length ? n : @"未命名"];
    self.pvTitle.text = t.length ? t : @"点击咨询";
    self.pvLink.text  = l.length ? l : @"未设置跳转链接";

    if (c.length) {
        __weak typeof(self) ws = self;
        AHRAsyncLoadImage(c, ^(UIImage *img) {
            if (img) ws.pvCover.image = img;
        });
    } else {
        self.pvCover.image = AHRSymbol(@"app.gift.fill", 24);
    }
}

- (void)save {
    NSString *name = [self.fields[kMR_name].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *link = [self.fields[kMR_link].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!name.length || !link.length) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"请完善信息"
            message:@"「规则名称」和「跳转链接」不能为空！" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好的" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    for (NSString *k in self.fields) {
        self.rule[k] = [self.fields[k].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    }
    if (self.onSave) self.onSave(self.rule);
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)cancel { [self.navigationController popViewControllerAnimated:YES]; }

- (void)deleteRule {
    if (self.onDelete) self.onDelete();
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)testSendCurrentMiniApp {
    NSString *cid = AHRGetActiveConversationID();
    if (!cid || cid.length == 0) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"未检测到当前会话"
            message:@"请先在任一私信聊天中打开设置，插件才能捕获到会话ID并直接测试发送。" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    for (NSString *k in self.fields) {
        self.rule[k] = [self.fields[k].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    }
    AHRSendMiniAppCard(cid, self.rule);
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"已调用发送小程序"
        message:[NSString stringWithFormat:@"已向会话 %@ 尝试发送规则【%@】！请返回聊天查看。", cid, [self.rule[kMR_name] length] ? self.rule[kMR_name] : @"默认"]
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf { [tf resignFirstResponder]; return YES; }
- (void)textFieldDidBeginEditing:(UITextField *)tf {
    self.activeField = tf;
    dispatch_async(dispatch_get_main_queue(), ^{ [self scrollActiveFieldVisible]; });
}

- (void)kbWillChange:(NSNotification *)n {
    CGRect endF = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect endInView = [self.view convertRect:endF fromView:nil];
    CGFloat overlap = CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(endInView);
    CGFloat safeBottom = 0;
    if (@available(iOS 11.0, *)) safeBottom = self.view.safeAreaInsets.bottom;
    CGFloat bottom = MAX(0, overlap - safeBottom);

    UIEdgeInsets ins = self.scroll.contentInset;
    ins.bottom = bottom;
    self.scroll.contentInset = ins;
    UIEdgeInsets si = self.scroll.verticalScrollIndicatorInsets;
    si.bottom = bottom;
    self.scroll.verticalScrollIndicatorInsets = si;

    [self scrollActiveFieldVisible];
}

- (void)kbWillHide:(NSNotification *)n {
    UIEdgeInsets ins = self.scroll.contentInset;
    ins.bottom = 0;
    self.scroll.contentInset = ins;
    UIEdgeInsets si = self.scroll.verticalScrollIndicatorInsets;
    si.bottom = 0;
    self.scroll.verticalScrollIndicatorInsets = si;
}

- (void)scrollActiveFieldVisible {
    if (!self.activeField) return;
    UIView *card = self.activeField.superview.superview;
    if (!card) card = self.activeField;
    CGRect r = [self.scroll convertRect:card.bounds fromView:card];
    r = CGRectInset(r, 0, -16);
    [self.scroll scrollRectToVisible:r animated:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

#pragma mark - 小程序卡片规则列表主页

@interface AHRMiniAppEditor ()
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *rules;
@end

@implementation AHRMiniAppEditor

- (instancetype)init {
    if (@available(iOS 13.0, *)) return [super initWithStyle:UITableViewStyleInsetGrouped];
    return [super initWithStyle:UITableViewStyleGrouped];
}

+ (void)present {
    UIViewController *top = AHRTopVC();
    if (!top) return;
    UIViewController *check = top;
    if ([check isKindOfClass:[UINavigationController class]])
        check = [(UINavigationController *)check topViewController];
    if ([check isKindOfClass:[AHRMiniAppEditor class]]) return;

    AHRMiniAppEditor *editor = [[AHRMiniAppEditor alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:editor];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    if (@available(iOS 13.0, *)) nav.navigationBar.prefersLargeTitles = YES;
    [top presentViewController:nav animated:YES completion:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"小程序卡片";
    if (@available(iOS 11.0, *)) self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.rules = [AHRStore miniAppRules];

    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithTitle:@"完成"
        style:UIBarButtonItemStyleDone target:self action:@selector(dismissSelf)];
    done.tintColor = AHRAccent();
    self.navigationItem.leftBarButtonItem = done;
    UIBarButtonItem *add = [[UIBarButtonItem alloc]
        initWithImage:AHRSymbol(@"plus.circle.fill", 20) style:UIBarButtonItemStylePlain
        target:self action:@selector(addRule)];
    add.tintColor = AHRAccent();
    self.navigationItem.rightBarButtonItem = add;

    [self setupHeader];
}

- (void)setupHeader {
    CGFloat W = self.view.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, W, 140)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;

    UIVisualEffectView *glass = AHRGlassView();
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:glass];
    UIView *cv = glass.contentView;

    UIView *badge = [[UIView alloc] init];
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    AHRRoundContinuous(badge, 18);
    CAGradientLayer *g = [CAGradientLayer layer];
    g.frame = CGRectMake(0, 0, 60, 60);
    g.colors = @[(id)AHRAccent2().CGColor, (id)AHRAccent().CGColor];
    g.startPoint = CGPointMake(0,0); g.endPoint = CGPointMake(1,1);
    g.cornerRadius = 18; g.cornerCurve = kCACornerCurveContinuous;
    [badge.layer insertSublayer:g atIndex:0];
    UIImageView *bi = [[UIImageView alloc] initWithImage:AHRSymbol(@"app.gift.fill", 25)];
    bi.translatesAutoresizingMaskIntoConstraints = NO;
    bi.tintColor = [UIColor whiteColor];
    [badge addSubview:bi];
    [cv addSubview:badge];

    UILabel *t = [[UILabel alloc] init];
    t.text = @"小程序卡片 · 定制跳网页";
    t.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    t.textColor = [UIColor labelColor];
    t.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *s = [[UILabel alloc] init];
    s.text = @"配置规则名称与目标跳转链接（如 doubaoapps.com），点击「发送小程序」即可选择规则发出 Type 110 小程序卡片。";
    s.font = [UIFont systemFontOfSize:12.5];
    s.textColor = [UIColor secondaryLabelColor];
    s.numberOfLines = 0;
    s.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[t, s]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 5;
    texts.alignment = UIStackViewAlignmentLeading;
    texts.translatesAutoresizingMaskIntoConstraints = NO;
    [cv addSubview:texts];

    [NSLayoutConstraint activateConstraints:@[
        [glass.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [glass.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [glass.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [glass.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-8],
        [badge.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor constant:16],
        [badge.centerYAnchor constraintEqualToAnchor:cv.centerYAnchor],
        [badge.widthAnchor constraintEqualToConstant:60],
        [badge.heightAnchor constraintEqualToConstant:60],
        [bi.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
        [bi.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],
        [texts.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:14],
        [texts.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor constant:-16],
        [texts.centerYAnchor constraintEqualToAnchor:cv.centerYAnchor],
    ]];

    self.tableView.tableHeaderView = header;
}

- (void)dismissSelf { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)persist { [AHRStore saveMiniAppRules:self.rules]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return 1; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s {
    return self.rules.count + 1;
}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s {
    return @"小程序规则列表";
}
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {
    return @"左滑可删除规则；修改后可在聊天「+」面板点击「发送小程序」直接发出。";
}

- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.row == (NSInteger)self.rules.count) {
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        c.imageView.image = AHRSymbol(@"plus.circle.fill", 22);
        c.imageView.tintColor = AHRAccent();
        c.textLabel.text = @"添加小程序规则";
        c.textLabel.textColor = AHRAccent();
        c.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        return c;
    }

    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSDictionary *r = self.rules[ip.row];
    c.imageView.image = AHRSymbol(@"app.gift.fill", 24);
    c.imageView.tintColor = AHRAccent2();
    c.textLabel.text = [r[kMR_name] length] ? r[kMR_name] : @"未命名规则";
    c.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];

    NSString *title = [r[kMR_title] length] ? r[kMR_title] : @"点击咨询";
    NSString *link  = [r[kMR_link] length] ? r[kMR_link] : @"未设置链接";
    c.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", title, link];
    c.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return c;
}

- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [t deselectRowAtIndexPath:ip animated:YES];
    if (ip.row == (NSInteger)self.rules.count) [self addRule];
    else [self editRuleAtIndex:ip.row];
}

- (BOOL)tableView:(UITableView *)t canEditRowAtIndexPath:(NSIndexPath *)ip {
    return ip.row < (NSInteger)self.rules.count;
}
- (void)tableView:(UITableView *)t commitEditingStyle:(UITableViewCellEditingStyle)style
                                 forRowAtIndexPath:(NSIndexPath *)ip {
    if (style == UITableViewCellEditingStyleDelete) {
        [self.rules removeObjectAtIndex:ip.row];
        [self persist];
        [t deleteRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

- (void)addRule {
    NSMutableDictionary *r = [@{
        kMR_name:    @"",
        kMR_link:    @"",
        kMR_title:   @"点击咨询",
        kMR_cover:   @"",
        kMR_appId:   @"ttdffea94340c22af901",
        kMR_appName: @"成长伙伴"
    } mutableCopy];
    __weak typeof(self) ws = self;
    AHRMiniAppRuleEditViewController *vc = [AHRMiniAppRuleEditViewController new];
    vc.rule = r;
    vc.onSave = ^(NSMutableDictionary *saved) {
        [ws.rules addObject:saved];
        [ws persist];
        [ws.tableView reloadData];
    };
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)editRuleAtIndex:(NSInteger)idx {
    if (idx < 0 || idx >= (NSInteger)self.rules.count) return;
    __weak typeof(self) ws = self;
    AHRMiniAppRuleEditViewController *vc = [AHRMiniAppRuleEditViewController new];
    vc.rule = [self.rules[idx] mutableCopy];
    vc.onSave = ^(NSMutableDictionary *saved) {
        if (idx < (NSInteger)ws.rules.count) ws.rules[idx] = saved;
        [ws persist];
        [ws.tableView reloadData];
    };
    vc.onDelete = ^{
        if (idx < (NSInteger)ws.rules.count) [ws.rules removeObjectAtIndex:idx];
        [ws persist];
        [ws.tableView reloadData];
    };
    [self.navigationController pushViewController:vc animated:YES];
}

@end

#pragma mark - 取顶层 VC（供 +present 用）

static UIViewController *AHRTopVC(void) {
    UIWindow *w = nil;
    for (UIWindow *win in UIApplication.sharedApplication.windows) {
        if (win.isKeyWindow) { w = win; break; }
    }
    if (!w) w = UIApplication.sharedApplication.keyWindow;
    UIViewController *vc = w.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}
