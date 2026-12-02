#!/bin/zsh
# 在本机编译并安装「访达新建」。所有源码和空白模板均包含在此文件中。
set -euo pipefail
umask 022
mode=install
if (( $# )); then
    if [[ $# != 2 || $1 != --build-only || ! -d $2 ]]; then
        print -u2 '用法：zsh FinderNewFile.command，或加上 --build-only 已存在的目录'
        exit 2
    fi
    mode=build
    target_dir=${2:A}
else
    target_dir="$HOME/Applications"
fi
target="$target_dir/访达新建.app"
operation=install
if [[ -e $target || -L $target ]]; then
    if [[ -L $target || ! -d $target ]] || [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist" 2>/dev/null)" != local.findertools.newdocument ]]; then
        print -u2 "目标已被其他文件占用：$target"
        exit 1
    fi
    operation=upgrade
fi
if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
    print -u2 '首次编译需要 Apple 命令行开发工具。请运行 xcode-select --install，安装完成后再次运行本文件。'
    exit 1
fi
/bin/mkdir -p "$target_dir"
stage=$(/usr/bin/mktemp -d "$target_dir/.newfile-build.XXXXXXXX")
trap '/bin/rm -rf "$stage"' EXIT
app="$stage/访达新建.app"
ext="$app/Contents/PlugIns/NewFileMenu.appex"
resources="$ext/Contents/Resources"
/bin/mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$ext/Contents/MacOS" "$resources"
cat > "$stage/Core.h" <<'NEWFILE_SOURCE'
#import <Foundation/Foundation.h>
NSArray<NSString *> *fileTypes(void);
NSString *displayName(NSString *extension);
NSURL *createDocument(NSURL *directory, NSString *extension, NSURL *resources, NSError **error);
NEWFILE_SOURCE
cat > "$stage/Core.m" <<'NEWFILE_SOURCE'
#import "Core.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

NSArray<NSString *> *fileTypes(void) { return @[@"txt", @"docx", @"xlsx", @"zip"]; }
NSString *displayName(NSString *extension) {
    return @{@"txt": @"新建文本文档", @"docx": @"新建 Word 文档", @"xlsx": @"新建 Excel 表格", @"zip": @"新建 ZIP 压缩包"}[extension];
}

NSURL *createDocument(NSURL *directory, NSString *extension, NSURL *resources, NSError **error) {
    NSString *name = displayName(extension);
    if (!directory.isFileURL || !name) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EINVAL userInfo:nil];
        return nil;
    }
    NSURL *template = [resources URLByAppendingPathComponent:[@"blank" stringByAppendingPathExtension:extension]];
    NSData *data = [NSData dataWithContentsOfURL:template options:0 error:error];
    if (!data) return nil;

    NSURL *pattern = [directory URLByAppendingPathComponent:@".finder-newfile.XXXXXX"];
    char *temporary = strdup(pattern.fileSystemRepresentation);
    if (!temporary) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM userInfo:nil];
        return nil;
    }
    int fd = mkstemp(temporary);
    int failure = fd < 0 ? errno : 0;
    NSURL *result = nil;
    if (fd >= 0) {
        const unsigned char *bytes = data.bytes;
        NSUInteger offset = 0;
        while (offset < data.length) {
            ssize_t written = write(fd, bytes + offset, data.length - offset);
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) { failure = written < 0 ? errno : EIO; break; }
            offset += (NSUInteger)written;
        }
        if (close(fd) < 0 && !failure) failure = errno;
        // Publish the complete file in one step. Existing items, including symlinks, always win.
        for (NSUInteger n = 1; !failure; n++) {
            NSString *stem = n == 1 ? name
                                    : [NSString stringWithFormat:@"%@ %lu", name, (unsigned long)n];
            NSURL *candidate = [directory URLByAppendingPathComponent:[stem stringByAppendingPathExtension:extension]];
            if (renamex_np(temporary, candidate.fileSystemRepresentation, RENAME_EXCL) == 0) {
                result = candidate;
                break;
            }
            if (errno != EEXIST) failure = errno;
        }
        if (!result) unlink(temporary);
    }
    free(temporary);
    if (!result && error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:failure userInfo:nil];
    return result;
}
NEWFILE_SOURCE
cat > "$stage/Menu.m" <<'NEWFILE_SOURCE'
#import <AppKit/AppKit.h>
#import <FinderSync/FinderSync.h>
#import "Core.h"
#include <pwd.h>
#include <unistd.h>
#include <errno.h>

@interface NewFileMenu : FIFinderSync
@end

@implementation NewFileMenu
- (instancetype)init {
    self = [super init];
    if (self) {
        struct passwd *user = getpwuid(getuid());
        if (user && user->pw_dir) {
            NSURL *home = [NSURL fileURLWithFileSystemRepresentation:user->pw_dir isDirectory:YES relativeToURL:nil];
            FIFinderSyncController.defaultController.directoryURLs = [NSSet setWithObject:home];
        }
    }
    return self;
}

- (NSMenu *)menuForMenuKind:(FIMenuKind)kind {
    BOOL forItem = kind == FIMenuKindContextualMenuForItems;
    if (!forItem && kind != FIMenuKindContextualMenuForContainer) return nil;
    FIFinderSyncController *finder = FIFinderSyncController.defaultController;
    if (forItem ? finder.selectedItemURLs.count != 1 : !finder.targetedURL.isFileURL) return nil;

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    [self addItemTo:menu title:@"新建终端" icon:@"TerminalSolid" template:YES action:forItem ? @selector(terminalAtItem:) : @selector(terminalHere:)];

    NSMenuItem *group = [menu addItemWithTitle:@"新建文件" action:nil keyEquivalent:@""];
    NSMenu *files = [[NSMenu alloc] initWithTitle:group.title];
    group.submenu = files;
    [self addItemTo:files title:@"文本文件" icon:@"TextOutline" template:YES action:forItem ? @selector(textAtItem:) : @selector(textHere:)];
    [self addItemTo:files title:@"Excel 表格" icon:@"ExcelGreen" template:NO action:forItem ? @selector(excelAtItem:) : @selector(excelHere:)];
    [self addItemTo:files title:@"Word 文档" icon:@"WordBlue" template:NO action:forItem ? @selector(wordAtItem:) : @selector(wordHere:)];
    [self addItemTo:files title:@"ZIP 压缩包" icon:@"ZipArchive" template:NO action:forItem ? @selector(zipAtItem:) : @selector(zipHere:)];
    if (forItem && [self selectedZip]) {
        [self addItemTo:files title:@"编辑 ZIP 压缩包" icon:@"ZipArchive" template:NO action:@selector(editZip:)];
    }
    return menu;
}

- (void)addItemTo:(NSMenu *)menu title:(NSString *)title icon:(NSString *)name template:(BOOL)isTemplate action:(SEL)action {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    NSURL *url = [[NSBundle bundleForClass:NewFileMenu.class] URLForResource:name withExtension:@"pdf"];
    if (!url) return;
    NSImage *image = [[NSImage alloc] initWithContentsOfURL:url];
    image.size = NSMakeSize(18, 18);
    image.template = isTemplate;
    item.image = image;
}

// Finder delivers a copy of the menu item. Only use the action selector and the live Finder context.
- (void)textHere:(id)sender    { [self createType:@"txt"  forItem:NO]; }
- (void)wordHere:(id)sender    { [self createType:@"docx" forItem:NO]; }
- (void)excelHere:(id)sender   { [self createType:@"xlsx" forItem:NO]; }
- (void)textAtItem:(id)sender  { [self createType:@"txt"  forItem:YES]; }
- (void)wordAtItem:(id)sender  { [self createType:@"docx" forItem:YES]; }
- (void)excelAtItem:(id)sender { [self createType:@"xlsx" forItem:YES]; }

- (void)zipHere:(id)sender { [self createType:@"zip" forItem:NO]; }
- (void)zipAtItem:(id)sender { [self createType:@"zip" forItem:YES]; }
- (NSURL *)selectedZip {
    NSArray<NSURL *> *items = FIFinderSyncController.defaultController.selectedItemURLs;
    NSURL *url = items.firstObject;
    if (items.count != 1 || ![url.pathExtension.lowercaseString isEqual:@"zip"]) return nil;
    NSNumber *regular = nil;
    [url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
    return regular.boolValue ? url : nil;
}
- (void)editZip:(id)sender {
    NSURL *url = [self selectedZip];
    if (url) [self openZip:url];
}
- (void)openZip:(NSURL *)url {
    NSURL *app = [NSBundle bundleForClass:NewFileMenu.class].bundleURL;
    // Extension lives under the containing application's Contents/PlugIns.
    for (NSInteger i = 0; i < 3; i++) app = app.URLByDeletingLastPathComponent;
    [NSWorkspace.sharedWorkspace openURLs:@[url] withApplicationAtURL:app configuration:[NSWorkspaceOpenConfiguration configuration]
                        completionHandler:^(NSRunningApplication *running, NSError *error) {
        if (error) dispatch_async(dispatch_get_main_queue(), ^{ [self showError:@"未能打开 ZIP 编辑器" folder:url error:error]; });
    }];
}
- (void)terminalHere:(id)sender   { [self openTerminalForItem:NO]; }
- (void)terminalAtItem:(id)sender { [self openTerminalForItem:YES]; }

- (NSURL *)destinationForItem:(BOOL)forItem error:(NSError **)error {
    FIFinderSyncController *finder = FIFinderSyncController.defaultController;
    if (!forItem) return finder.targetedURL;
    NSArray<NSURL *> *selected = finder.selectedItemURLs;
    if (selected.count != 1) return nil;
    NSURL *item = selected.firstObject;
    NSDictionary *values = [item resourceValuesForKeys:@[NSURLIsDirectoryKey, NSURLIsPackageKey] error:error];
    if (!values) return nil;
    if ([values[NSURLIsDirectoryKey] boolValue] && ![values[NSURLIsPackageKey] boolValue]) return item;
    return item.URLByDeletingLastPathComponent;
}

- (void)openTerminalForItem:(BOOL)forItem {
    NSError *error = nil;
    NSURL *folder = [self destinationForItem:forItem error:&error];
    NSNumber *isDirectory = nil;
    if (!folder.isFileURL || ![folder getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:&error] || !isDirectory.boolValue) {
        [self showError:@"未能打开终端" folder:folder error:error];
        return;
    }

    // Terminal accepts folders as documents and starts a shell in that directory.
    NSURL *terminal = [NSURL fileURLWithPath:@"/System/Applications/Utilities/Terminal.app" isDirectory:YES];
    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
    configuration.activates = YES;
    [NSWorkspace.sharedWorkspace openURLs:@[folder] withApplicationAtURL:terminal configuration:configuration
                        completionHandler:^(NSRunningApplication *app, NSError *launchError) {
        if (launchError) dispatch_async(dispatch_get_main_queue(), ^{
            [self showError:@"未能打开终端" folder:folder error:launchError];
        });
    }];
}

- (void)createType:(NSString *)type forItem:(BOOL)forItem {
    NSError *error = nil;
    NSURL *folder = [self destinationForItem:forItem error:&error];
    NSURL *resources = [NSBundle bundleForClass:NewFileMenu.class].resourceURL;
    NSURL *file = nil;
    if (folder.isFileURL) {
        file = createDocument(folder, type, resources, &error);
        if (!file && [error.domain isEqual:NSPOSIXErrorDomain] && (error.code == EPERM || error.code == EACCES)) {
            // The user can grant access to this folder through the system file picker.
            NSOpenPanel *panel = [NSOpenPanel openPanel];
            panel.directoryURL = folder;
            panel.canChooseDirectories = YES;
            panel.canChooseFiles = NO;
            panel.canCreateDirectories = NO;
            panel.message = @"访达新建需要此文件夹的写入权限。请选择要创建文件的文件夹。";
            panel.prompt = @"在此处新建";
            [NSApp activateIgnoringOtherApps:YES];
            if ([panel runModal] != NSModalResponseOK || !panel.URL) return;
            folder = panel.URL;
            BOOL scoped = [folder startAccessingSecurityScopedResource];
            file = createDocument(folder, type, resources, &error);
            if (scoped) [folder stopAccessingSecurityScopedResource];
        }
    }
    if (file) {
        if ([type isEqual:@"zip"]) [self openZip:file];
        else [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[file]];
        return;
    }
    [self showError:@"未能新建文件" folder:folder error:error];
}

- (void)showError:(NSString *)title folder:(NSURL *)folder error:(NSError *)error {
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    NSString *detail = error ? [NSString stringWithFormat:@"%@（%@ %ld）", error.localizedDescription, error.domain, (long)error.code]
                             : @"访达没有提供有效的目标文件夹。请在普通文件夹的空白处重试。";
    alert.informativeText = folder ? [NSString stringWithFormat:@"%@\n%@", folder.path, detail] : detail;
    NSLog(@"访达新建：%@", alert.informativeText);
    [alert addButtonWithTitle:@"好"];
    [NSApp activateIgnoringOtherApps:YES];
    [alert runModal];
}
@end
NEWFILE_SOURCE
cat > "$stage/Host.m" <<'NEWFILE_SOURCE'
#import <AppKit/AppKit.h>
#import <FinderSync/FinderSync.h>
#import "Editor.h"

@interface Host : NSObject <NSApplicationDelegate>
@property(strong) NSMutableDictionary<NSURL *, ZipEditor *> *editors;
@end
@implementation Host
- (instancetype)init {
    if ((self = [super init])) _editors = [NSMutableDictionary dictionary];
    return self;
}
- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    NSMenu *bar = [NSMenu new];
    NSMenuItem *appItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"访达新建"];
    [appMenu addItemWithTitle:@"退出访达新建" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    NSMenuItem *editItem = [bar addItemWithTitle:@"编辑" action:nil keyEquivalent:@""];
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"编辑"];
    [edit addItemWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = edit;
    NSApp.mainMenu = bar;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(closed:) name:NSWindowWillCloseNotification object:nil];
}
- (void)closed:(NSNotification *)note {
    for (NSURL *url in self.editors.allKeys)
        if (self.editors[url].window == note.object) [self.editors removeObjectForKey:url];
}
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *item in urls) {
        if (!item.isFileURL || ![item.pathExtension.lowercaseString isEqual:@"zip"]) continue;
        NSURL *url = item.URLByResolvingSymlinksInPath.URLByStandardizingPath;
        ZipEditor *editor = self.editors[url];
        if (!editor) self.editors[url] = editor = [[ZipEditor alloc] initWithURL:url];
        [editor showWindow:nil];
        [editor.window makeKeyAndOrderFront:nil];
        [editor refresh];
    }
    [app activateIgnoringOtherApps:YES];
}
- (BOOL)applicationOpenUntitledFile:(NSApplication *)app {
    [app activateIgnoringOtherApps:YES];
    BOOL active = FIFinderSyncController.isExtensionEnabled;
    NSAlert *alert = [NSAlert new];
    alert.messageText = active ? @"访达新建 1.5 已启用" : @"启用「访达新建 1.5」";
    alert.informativeText = active ? @"右键选择「新建终端」，或展开「新建文件」选择文件类型。右键已有 ZIP 时，同一子菜单提供「编辑 ZIP 压缩包」。"
                                  : @"在扩展设置的「访达」中启用「访达新建」。";
    [alert addButtonWithTitle:active ? @"完成" : @"打开扩展设置"];
    [alert addButtonWithTitle:active ? @"打开扩展设置" : @"稍后"];
    NSModalResponse choice = [alert runModal];
    if (choice == (active ? NSAlertSecondButtonReturn : NSAlertFirstButtonReturn))
        [FIFinderSyncController showExtensionManagementInterface];
    if (!self.editors.count) [app terminate:nil];
    return YES;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    for (ZipEditor *editor in self.editors.allValues) if (editor.busy) { NSBeep(); return NSTerminateCancel; }
    return NSTerminateNow;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
@end
int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) Host *host = [Host new];
        app.delegate = host;
        [app run];
    }
    return 0;
}
NEWFILE_SOURCE
cat > "$stage/Editor.m" <<'NEWFILE_SOURCE'
#import "Editor.h"

@interface ZipDrop : NSBox
@property(copy) void (^accept)(NSArray<NSURL *> *);
@end
@implementation ZipDrop
- (NSView *)hitTest:(NSPoint)p { return [super hitTest:p] ? self : nil; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [sender.draggingPasteboard canReadObjectForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}] ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    if (!urls.count || !self.accept) return NO;
    self.accept(urls);
    return YES;
}
@end

static NSDictionary *runWorker(NSDictionary *request) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
    NSString *script = [NSBundle.mainBundle pathForResource:@"zip_editor" ofType:@"py"];
    if (!script) return @{@"error":@"缺少 ZIP 组件，请重新安装访达新建。"};
    task.arguments = @[@"-I", @"-B", script];
    NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
    task.standardInput = input;
    task.standardOutput = output;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) return @{@"error":error.localizedDescription};
    NSData *json = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    [input.fileHandleForWriting writeData:json error:&error];
    [input.fileHandleForWriting closeFile];
    NSData *reply = [output.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    NSDictionary *result = [NSJSONSerialization JSONObjectWithData:reply options:0 error:nil];
    if (![result isKindOfClass:NSDictionary.class] || task.terminationStatus)
        return @{@"error":error.localizedDescription ?: @"ZIP 组件未能完成操作。"};
    return result;
}

@implementation ZipEditor {
    NSURL *_url;
    NSTextView *_contents;
    NSTextField *_status;
    NSButton *_add;
    ZipDrop *_drop;
    BOOL _editable;
}
- (instancetype)initWithURL:(NSURL *)url {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,560,420)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    self = [super initWithWindow:w];
    if (!self) return nil;
    _url = url;
    w.title = url.lastPathComponent;
    w.representedURL = url;
    w.minSize = NSMakeSize(390,320);
    w.delegate = self;
    [w center];
    NSView *v = w.contentView;
    _status = [NSTextField labelWithString:@"正在读取…"];
    _status.frame = NSMakeRect(18,385,520,19);
    _status.autoresizingMask = NSViewWidthSizable|NSViewMinYMargin;
    [v addSubview:_status];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16,112,528,264)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.autoresizingMask = NSViewWidthSizable|NSViewHeightSizable;
    _contents = [[NSTextView alloc] initWithFrame:scroll.contentView.bounds];
    _contents.editable = NO;
    _contents.richText = NO;
    _contents.textContainerInset = NSMakeSize(8,7);
    _contents.autoresizingMask = NSViewWidthSizable;
    scroll.documentView = _contents;
    [v addSubview:scroll];
    _drop = [[ZipDrop alloc] initWithFrame:NSMakeRect(16,53,528,47)];
    _drop.titlePosition = NSNoTitle;
    _drop.autoresizingMask = NSViewWidthSizable;
    NSTextField *hint = [NSTextField labelWithString:@"将文件或文件夹拖到这里"];
    hint.frame = NSMakeRect(0,9,510,20);
    hint.alignment = NSTextAlignmentCenter;
    hint.autoresizingMask = NSViewWidthSizable;
    [_drop.contentView addSubview:hint];
    __weak ZipEditor *weakSelf = self;
    _drop.accept = ^(NSArray *urls){ [weakSelf addURLs:urls]; };
    [v addSubview:_drop];
    _add = [NSButton buttonWithTitle:@"添加文件或文件夹…" target:self action:@selector(choose:)];
    _add.frame = NSMakeRect(16,12,158,32);
    [v addSubview:_add];
    return self;
}

- (void)refresh {
    if (!self.busy) [self perform:@{@"archive":_url.path, @"operation":@"list"}];
}
- (BOOL)windowShouldClose:(NSWindow *)sender { if (self.busy) NSBeep(); return !self.busy; }
- (void)choose:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = YES;
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = YES;
    panel.prompt = @"添加";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r == NSModalResponseOK) [self addURLs:panel.URLs];
    }];
}
- (void)addURLs:(NSArray<NSURL *> *)urls {
    if (self.busy || !_editable || !urls.count) return;
    [self perform:@{@"operation":@"add", @"archive":_url.path, @"paths":[urls valueForKey:@"path"], @"policy":@"ask"}];
}
- (void)perform:(NSDictionary *)request {
    _busy = YES;
    _add.enabled = NO;
    [_drop unregisterDraggedTypes];
    _status.stringValue = [request[@"operation"] isEqual:@"list"] ? @"正在读取…" : @"正在更新压缩包…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSDictionary *result = runWorker(request);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            if (result[@"entries"]) {
                NSArray *entries = result[@"entries"];
                self->_contents.string = [entries componentsJoinedByString:@"\n"];
                self->_editable = ![result[@"encrypted"] boolValue];
                self->_status.stringValue = [NSString stringWithFormat:@"%lu 个条目%@", (unsigned long)entries.count,
                    self->_editable ? @"" : @" · 加密 ZIP，仅供查看"];
            } else if (result[@"error"]) {
                self->_status.stringValue = @"操作未完成";
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"无法完成 ZIP 操作";
                alert.informativeText = result[@"error"];
                [alert beginSheetModalForWindow:self.window completionHandler:nil];
            } else if (result[@"conflicts"]) {
                self->_status.stringValue = @"请选择如何处理重名项目";
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"遇到同名项目";
                alert.informativeText = [NSString stringWithFormat:@"例如「%@」。选择将应用于本次所有重名项目；替换同名文件夹会替换其全部内容。", [result[@"conflicts"] firstObject]];
                [alert addButtonWithTitle:@"保留两者"];
                [alert addButtonWithTitle:@"取消"];
                [alert addButtonWithTitle:@"替换"];
                [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
                    if (r == NSAlertSecondButtonReturn) { [self refresh]; return; }
                    NSMutableDictionary *retry = request.mutableCopy;
                    retry[@"policy"] = r == NSAlertFirstButtonReturn ? @"keep" : @"replace";
                    [self perform:retry];
                }];
                return;
            }
            self->_add.enabled = self->_editable;
            if (self->_editable) [self->_drop registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
        });
    });
}
@end
NEWFILE_SOURCE
cat > "$stage/Editor.h" <<'NEWFILE_SOURCE'
#import <AppKit/AppKit.h>
@interface ZipEditor : NSWindowController <NSWindowDelegate>
- (instancetype)initWithURL:(NSURL *)url;
- (void)refresh;
@property(nonatomic, readonly) BOOL busy;
@end
NEWFILE_SOURCE
cat > "$stage/Publish.c" <<'NEWFILE_SOURCE'
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc != 4) return 2;
    unsigned int mode = strcmp(argv[1], "upgrade") == 0 ? RENAME_SWAP : RENAME_EXCL;
    if (renamex_np(argv[2], argv[3], mode) < 0) {
        perror("无法安装访达新建");
        return 1;
    }
    return 0;
}
NEWFILE_SOURCE
cat > "$app/Contents/Resources/zip_editor.py" <<'NEWFILE_SOURCE'
"""File operations for the AppKit ZIP editor. The app sends one JSON request on stdin."""
import copy
import ctypes
import fcntl
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import unicodedata
import zipfile


def key(name):
    return unicodedata.normalize("NFC", name).casefold()


def root(name):
    return key(name.split("/", 1)[0])


def listing(archive):
    infos = archive.infolist()
    return {"entries": [i.filename for i in infos], "encrypted": any(i.flag_bits & 1 for i in infos)}


def stamp(path):
    s = path.stat()
    return s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns


def add_tree(out, path, name):
    mode = path.lstat().st_mode
    if stat.S_ISLNK(mode):
        raise ValueError(f"选中内容含符号链接，无法添加：{path}")
    if stat.S_ISDIR(mode):
        out.write(path, name + "/")
        for child in sorted(path.iterdir()):
            add_tree(out, child, name + "/" + child.name)
    elif stat.S_ISREG(mode):
        before = stamp(path)
        out.write(path, name)
        if stamp(path) != before:
            raise ValueError(f"文件在读取期间发生了变化，请重试：{path}")
    else:
        raise ValueError(f"无法添加此类型的项目：{path}")


def preserve_metadata(source, destination):
    # macOS copyfile(3), COPYFILE_METADATA = ACL | STAT | XATTR.
    copyfile = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True).copyfile
    copyfile.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_uint32]
    if copyfile(os.fsencode(source), os.fsencode(destination), None, 7):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err), str(source))


def update(path, paths, policy):
    # Lock the containing directory, since publishing changes the archive inode.
    directory = os.open(path.parent, os.O_RDONLY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX)
        if not os.access(path, os.W_OK):
            raise PermissionError(f"压缩包是只读的：{path.name}")
        original = stamp(path)
        with zipfile.ZipFile(path) as src:
            infos = src.infolist()
            if any(i.flag_bits & 1 for i in infos):
                raise ValueError("加密 ZIP 仅支持查看。")
            existing = {root(i.filename) for i in infos}
            taken = set(existing)
            planned = {}
            replaced = set()
            conflicts = []
            for item in paths:
                resolved = item.resolve(strict=True)
                if resolved == path or resolved in path.parents or os.path.samefile(resolved, path):
                    raise ValueError("不能把压缩包自身或包含它的文件夹添加到包中。")
                name = item.name
                item_key = key(name)
                if item_key in taken:
                    conflicts.append(name)
                    if policy == "keep":
                        suffix = "" if item.is_dir() else item.suffix
                        stem = name[:-len(suffix)] if suffix else name
                        number = 2
                        while key(f"{stem} {number}{suffix}") in taken:
                            number += 1
                        name = f"{stem} {number}{suffix}"
                        item_key = key(name)
                    elif item_key in existing:
                        replaced.add(item_key)
                taken.add(item_key)
                planned[item_key] = (item, name)
            if conflicts and policy == "ask":
                return {"conflicts": conflicts}
            fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".finder-zip-")
            os.close(fd)
            try:
                if not replaced:
                    shutil.copyfile(path, tmp)
                with zipfile.ZipFile(tmp, "w" if replaced else "a", compression=zipfile.ZIP_DEFLATED,
                                     strict_timestamps=False) as out:
                    if replaced:
                        out.comment = src.comment
                        for info in infos:
                            if root(info.filename) in replaced:
                                continue
                            with src.open(info) as reader, out.open(copy.copy(info), "w") as writer:
                                shutil.copyfileobj(reader, writer, 1024 * 1024)
                    for item, name in planned.values():
                        add_tree(out, item, name)
                with zipfile.ZipFile(tmp) as ready:
                    result = listing(ready)
                preserve_metadata(path, tmp)
                os.utime(tmp, None)
                if stamp(path) != original:
                    raise ValueError("压缩包已被其他程序修改，请重新打开后再试。")
                os.replace(tmp, path)
                return result
            finally:
                if os.path.exists(tmp):
                    os.unlink(tmp)
    finally:
        os.close(directory)


def main(request):
    path = Path(request["archive"]).resolve(strict=True)
    policy = request.get("policy", "ask")
    if request["operation"] == "list":
        with zipfile.ZipFile(path) as archive:
            return listing(archive)
    if request["operation"] != "add" or policy not in {"ask", "keep", "replace"}:
        raise ValueError("无效的 ZIP 操作。")
    paths = [Path(p) for p in request["paths"]]
    if not paths:
        raise ValueError("请选择要添加的文件或文件夹。")
    return update(path, paths, policy)


if __name__ == "__main__":
    try:
        response = main(json.load(sys.stdin))
    except zipfile.BadZipFile:
        response = {"error": "压缩包损坏，或不是可读取的 ZIP 格式。"}
    except Exception as exc:
        response = {"error": str(exc)}
    print(json.dumps(response, ensure_ascii=True))
NEWFILE_SOURCE
cat > "$app/Contents/Info.plist" <<'NEWFILE_SOURCE'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh_CN</string>
	<key>CFBundleDisplayName</key>
	<string>访达新建</string>
	<key>CFBundleDocumentTypes</key>
	<array>
		<dict>
			<key>CFBundleTypeName</key>
			<string>ZIP archive</string>
			<key>CFBundleTypeRole</key>
			<string>Editor</string>
			<key>LSHandlerRank</key>
			<string>Alternate</string>
			<key>LSItemContentTypes</key>
			<array>
				<string>public.zip-archive</string>
			</array>
		</dict>
	</array>
	<key>CFBundleExecutable</key>
	<string>NewFile</string>
	<key>CFBundleIdentifier</key>
	<string>local.findertools.newdocument</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>访达新建</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.5</string>
	<key>CFBundleVersion</key>
	<string>6</string>
	<key>LSMinimumSystemVersion</key>
	<string>12.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
NEWFILE_SOURCE
cat > "$ext/Contents/Info.plist" <<'NEWFILE_SOURCE'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh_CN</string>
	<key>CFBundleDisplayName</key>
	<string>访达新建</string>
	<key>CFBundleExecutable</key>
	<string>NewFileMenu</string>
	<key>CFBundleIdentifier</key>
	<string>local.findertools.newdocument.menu</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>访达新建</string>
	<key>CFBundlePackageType</key>
	<string>XPC!</string>
	<key>CFBundleShortVersionString</key>
	<string>1.5</string>
	<key>CFBundleVersion</key>
	<string>6</string>
	<key>LSMinimumSystemVersion</key>
	<string>12.0</string>
	<key>NSExtension</key>
	<dict>
		<key>NSExtensionAttributes</key>
		<dict/>
		<key>NSExtensionPointIdentifier</key>
		<string>com.apple.FinderSync</string>
		<key>NSExtensionPrincipalClass</key>
		<string>NewFileMenu</string>
	</dict>
</dict>
</plist>
NEWFILE_SOURCE
cat > "$stage/menu-entitlements.plist" <<'NEWFILE_SOURCE'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.app-sandbox</key>
	<true/>
	<key>com.apple.security.files.user-selected.read-write</key>
	<true/>
	<key>com.apple.security.temporary-exception.files.home-relative-path.read-write</key>
	<array>
		<string>/</string>
	</array>
</dict>
</plist>
NEWFILE_SOURCE
/usr/bin/base64 -D > "$resources/blank.docx" <<'NEWFILE_ASSET'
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
NEWFILE_ASSET
/usr/bin/base64 -D > "$resources/blank.xlsx" <<'NEWFILE_ASSET'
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
DwAAAAA=
NEWFILE_ASSET
/usr/bin/base64 -D > "$resources/blank.zip" <<'NEWFILE_ASSET'
UEsFBgAAAAAAAAAAAAAAAAAAAAAAAA==
NEWFILE_ASSET
/usr/bin/base64 -D > "$resources/ExcelGreen.pdf" <<'NEWFILE_ASSET'
JVBERi0xLjQKJZOMi54gUmVwb3J0TGFiIEdlbmVyYXRlZCBQREYgZG9jdW1lbnQgKG9wZW5zb3Vy
Y2UpCjEgMCBvYmoKPDwKL0YxIDIgMCBSIC9GMiAzIDAgUgo+PgplbmRvYmoKMiAwIG9iago8PAov
QmFzZUZvbnQgL0hlbHZldGljYSAvRW5jb2RpbmcgL1dpbkFuc2lFbmNvZGluZyAvTmFtZSAvRjEg
L1N1YnR5cGUgL1R5cGUxIC9UeXBlIC9Gb250Cj4+CmVuZG9iagozIDAgb2JqCjw8Ci9CYXNlRm9u
dCAvSGVsdmV0aWNhLUJvbGQgL0VuY29kaW5nIC9XaW5BbnNpRW5jb2RpbmcgL05hbWUgL0YyIC9T
dWJ0eXBlIC9UeXBlMSAvVHlwZSAvRm9udAo+PgplbmRvYmoKNCAwIG9iago8PAovQ29udGVudHMg
OCAwIFIgL01lZGlhQm94IFsgMCAwIDI0IDI0IF0gL1BhcmVudCA3IDAgUiAvUmVzb3VyY2VzIDw8
Ci9Gb250IDEgMCBSIC9Qcm9jU2V0IFsgL1BERiAvVGV4dCAvSW1hZ2VCIC9JbWFnZUMgL0ltYWdl
SSBdCj4+IC9Sb3RhdGUgMCAvVHJhbnMgPDwKCj4+IAogIC9UeXBlIC9QYWdlCj4+CmVuZG9iago1
IDAgb2JqCjw8Ci9QYWdlTW9kZSAvVXNlTm9uZSAvUGFnZXMgNyAwIFIgL1R5cGUgL0NhdGFsb2cK
Pj4KZW5kb2JqCjYgMCBvYmoKPDwKL0F1dGhvciAoYW5vbnltb3VzKSAvQ3JlYXRpb25EYXRlIChE
OjIwMDAwMTAxMDAwMDAwKzAwJzAwJykgL0NyZWF0b3IgKGFub255bW91cykgL0tleXdvcmRzICgp
IC9Nb2REYXRlIChEOjIwMDAwMTAxMDAwMDAwKzAwJzAwJykgL1Byb2R1Y2VyIChSZXBvcnRMYWIg
UERGIExpYnJhcnkgLSBcKG9wZW5zb3VyY2VcKSkgCiAgL1N1YmplY3QgKHVuc3BlY2lmaWVkKSAv
VGl0bGUgKHVudGl0bGVkKSAvVHJhcHBlZCAvRmFsc2UKPj4KZW5kb2JqCjcgMCBvYmoKPDwKL0Nv
dW50IDEgL0tpZHMgWyA0IDAgUiBdIC9UeXBlIC9QYWdlcwo+PgplbmRvYmoKOCAwIG9iago8PAov
RmlsdGVyIFsgL0FTQ0lJODVEZWNvZGUgL0ZsYXRlRGVjb2RlIF0gL0xlbmd0aCA3NzAKPj4Kc3Ry
ZWFtCkdhcm9BNGBCKzAlIzAhKSRCQXMtPEtxMT4/NDQsLWRJRHRaIzE9XTcxQShTV2piRywpN0x0
Ojg/NytbUEY4KmdGOEZmK0VddFhZc0lERDM8I2FqVEAkOnA8O25JclciIWw+S0RHbWM/KDohM2En
K1ZxLlEoJm4xQisoOi1KOmRmTz0pPDVLJiNXXXIlUTdaPS45Mm5iRVZxJERHMCFHU0VcNFhUNGtx
KltvKVgwODU8TCo9NzNmLGdhVFt1ZTRWOiVvQDVqUmYnVjA0am1wI1xEN1ZzOD9saUQ0XUgmT18k
YiZSclpePUdVcFE9azA0R1hEOFQyPipeQldZJEdcOjB0Z2M2LUZsWjY6TCVDOF8hQEVEPjhtcVsl
P2FjYUBuQzp1cTV1OzhWMCtsMnAqai90Nl9GOG8nO2JlYUJxZ2QrQXNUR0VRTlNaUWsqJkwyIlxu
IW1rLjhIVUZPSVJcM3I6PlJKY1koUE50R1YuRmpOblMnVHUzXlJOXFlNZDByVCYsWXNNTEtCKj8l
MDlDUjZqOmRcaDg9Z3I8TDg1YjZfJyZPYUE8I1s8UGFlcWY0JTZFZGRyJWhNN0ZUN2hnPjFHWCVG
dTM7RyRfQWFlKFNuZjxrN2U9U01mUWc6PWgnQCVzUFUuV2c6aVQtXCctSG1kcVtIU1VFSjYldFNW
USpoNldfU1IjVUxnaUtUNlQmR0RjZ1AhaEIzcjxsLyRPNU8uQiskPkpsSFcvcSdUdTNeUk5cWU1k
MHJUJixZc01MS0IqPyUwOUNSNmo6ZFxoOD1ncjxMODViNl8nIUhSMHBPJiciUzEwT1hXWWFeQiRg
T1IuKDEvXztfNT90WWYpXmRIKiozLi5DJUg3S3VvcUJJU2wiRSxiNT45Q3NTNlJJR15vRmxYM1ZO
OCRZSCJxMWlMW0VWNFgpWWwxQDY3UlpfMTNCQmQpcCY8THBCJD5RSyhZYXA8WkArW1NKJD8nJiZm
NF0tW1dMVFs0Ky1udCknM19jR2dVUkRyVy8vLUMicn4+ZW5kc3RyZWFtCmVuZG9iagp4cmVmCjAg
OQowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwNjEgMDAwMDAgbiAKMDAwMDAwMDEwMiAwMDAw
MCBuIAowMDAwMDAwMjA5IDAwMDAwIG4gCjAwMDAwMDAzMjEgMDAwMDAgbiAKMDAwMDAwMDUxMiAw
MDAwMCBuIAowMDAwMDAwNTgwIDAwMDAwIG4gCjAwMDAwMDA4NDEgMDAwMDAgbiAKMDAwMDAwMDkw
MCAwMDAwMCBuIAp0cmFpbGVyCjw8Ci9JRCAKWzwxYzE3ODE5OGZiZGZhNTFiMjU5OTVkODlkNDEw
MjA0Mz48MWMxNzgxOThmYmRmYTUxYjI1OTk1ZDg5ZDQxMDIwNDM+XQolIFJlcG9ydExhYiBnZW5l
cmF0ZWQgUERGIGRvY3VtZW50IC0tIGRpZ2VzdCAob3BlbnNvdXJjZSkKCi9JbmZvIDYgMCBSCi9S
b290IDUgMCBSCi9TaXplIDkKPj4Kc3RhcnR4cmVmCjE3NjAKJSVFT0YK
NEWFILE_ASSET
/usr/bin/base64 -D > "$resources/TerminalSolid.pdf" <<'NEWFILE_ASSET'
JVBERi0xLjMKJZOMi54gUmVwb3J0TGFiIEdlbmVyYXRlZCBQREYgZG9jdW1lbnQgKG9wZW5zb3Vy
Y2UpCjEgMCBvYmoKPDwKL0YxIDIgMCBSCj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9CYXNlRm9udCAv
SGVsdmV0aWNhIC9FbmNvZGluZyAvV2luQW5zaUVuY29kaW5nIC9OYW1lIC9GMSAvU3VidHlwZSAv
VHlwZTEgL1R5cGUgL0ZvbnQKPj4KZW5kb2JqCjMgMCBvYmoKPDwKL0NvbnRlbnRzIDcgMCBSIC9N
ZWRpYUJveCBbIDAgMCAyNCAyNCBdIC9QYXJlbnQgNiAwIFIgL1Jlc291cmNlcyA8PAovRm9udCAx
IDAgUiAvUHJvY1NldCBbIC9QREYgL1RleHQgL0ltYWdlQiAvSW1hZ2VDIC9JbWFnZUkgXQo+PiAv
Um90YXRlIDAgL1RyYW5zIDw8Cgo+PiAKICAvVHlwZSAvUGFnZQo+PgplbmRvYmoKNCAwIG9iago8
PAovUGFnZU1vZGUgL1VzZU5vbmUgL1BhZ2VzIDYgMCBSIC9UeXBlIC9DYXRhbG9nCj4+CmVuZG9i
ago1IDAgb2JqCjw8Ci9BdXRob3IgKGFub255bW91cykgL0NyZWF0aW9uRGF0ZSAoRDoyMDAwMDEw
MTAwMDAwMCswMCcwMCcpIC9DcmVhdG9yIChhbm9ueW1vdXMpIC9LZXl3b3JkcyAoKSAvTW9kRGF0
ZSAoRDoyMDAwMDEwMTAwMDAwMCswMCcwMCcpIC9Qcm9kdWNlciAoUmVwb3J0TGFiIFBERiBMaWJy
YXJ5IC0gXChvcGVuc291cmNlXCkpIAogIC9TdWJqZWN0ICh1bnNwZWNpZmllZCkgL1RpdGxlICh1
bnRpdGxlZCkgL1RyYXBwZWQgL0ZhbHNlCj4+CmVuZG9iago2IDAgb2JqCjw8Ci9Db3VudCAxIC9L
aWRzIFsgMyAwIFIgXSAvVHlwZSAvUGFnZXMKPj4KZW5kb2JqCjcgMCBvYmoKPDwKL0ZpbHRlciBb
IC9BU0NJSTg1RGVjb2RlIC9GbGF0ZURlY29kZSBdIC9MZW5ndGggMzE1Cj4+CnN0cmVhbQpHYXFL
aV1sKGUzJSMrRjxMJCZwdTJAczh1ZS4sTCFdRS1JMjxDUWNgQSxRTTpNQHQ/WEUvcztzIkY4KSZy
PEBNWWk6Vl9RKHA0Kj9fP0FJLF1PKG9bVm5DcC0lbitWWiZpLzdYIUwqKlQtN243MENtI1pPTDVd
QF1mO1ZNLVRoaE8wXy4vPVpMIjNeWVcqdTdVTD5BPTtNW1BxMWVnKUY7OTVwYGRoLSQzV2EkJVxT
bF5XPGclU3NYXko/aV9CNWlVLj8wV1xBciZJIityPT1YLjhTMEZQLkk3ZCdBV2dJXUZLOkleO0Nw
ZmNbNzQ/KT5TPGY2a1xvWTJpJzJxZlhGdVNnS1xWPk1qQ3UvTWVZWWApKVpIQTJIVG8wZ21hMEJs
TFpLc0wxaEYpaDtuVFsoUHBdXG8xQ1sxfj5lbmRzdHJlYW0KZW5kb2JqCnhyZWYKMCA4CjAwMDAw
MDAwMDAgNjU1MzUgZiAKMDAwMDAwMDA2MSAwMDAwMCBuIAowMDAwMDAwMDkyIDAwMDAwIG4gCjAw
MDAwMDAxOTkgMDAwMDAgbiAKMDAwMDAwMDM5MCAwMDAwMCBuIAowMDAwMDAwNDU4IDAwMDAwIG4g
CjAwMDAwMDA3MTkgMDAwMDAgbiAKMDAwMDAwMDc3OCAwMDAwMCBuIAp0cmFpbGVyCjw8Ci9JRCAK
WzwxYzE3ODE5OGZiZGZhNTFiMjU5OTVkODlkNDEwMjA0Mz48MWMxNzgxOThmYmRmYTUxYjI1OTk1
ZDg5ZDQxMDIwNDM+XQolIFJlcG9ydExhYiBnZW5lcmF0ZWQgUERGIGRvY3VtZW50IC0tIGRpZ2Vz
dCAob3BlbnNvdXJjZSkKCi9JbmZvIDUgMCBSCi9Sb290IDQgMCBSCi9TaXplIDgKPj4Kc3RhcnR4
cmVmCjExODMKJSVFT0YK
NEWFILE_ASSET
/usr/bin/base64 -D > "$resources/TextOutline.pdf" <<'NEWFILE_ASSET'
JVBERi0xLjMKJZOMi54gUmVwb3J0TGFiIEdlbmVyYXRlZCBQREYgZG9jdW1lbnQgKG9wZW5zb3Vy
Y2UpCjEgMCBvYmoKPDwKL0YxIDIgMCBSCj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9CYXNlRm9udCAv
SGVsdmV0aWNhIC9FbmNvZGluZyAvV2luQW5zaUVuY29kaW5nIC9OYW1lIC9GMSAvU3VidHlwZSAv
VHlwZTEgL1R5cGUgL0ZvbnQKPj4KZW5kb2JqCjMgMCBvYmoKPDwKL0NvbnRlbnRzIDcgMCBSIC9N
ZWRpYUJveCBbIDAgMCAyNCAyNCBdIC9QYXJlbnQgNiAwIFIgL1Jlc291cmNlcyA8PAovRm9udCAx
IDAgUiAvUHJvY1NldCBbIC9QREYgL1RleHQgL0ltYWdlQiAvSW1hZ2VDIC9JbWFnZUkgXQo+PiAv
Um90YXRlIDAgL1RyYW5zIDw8Cgo+PiAKICAvVHlwZSAvUGFnZQo+PgplbmRvYmoKNCAwIG9iago8
PAovUGFnZU1vZGUgL1VzZU5vbmUgL1BhZ2VzIDYgMCBSIC9UeXBlIC9DYXRhbG9nCj4+CmVuZG9i
ago1IDAgb2JqCjw8Ci9BdXRob3IgKGFub255bW91cykgL0NyZWF0aW9uRGF0ZSAoRDoyMDAwMDEw
MTAwMDAwMCswMCcwMCcpIC9DcmVhdG9yIChhbm9ueW1vdXMpIC9LZXl3b3JkcyAoKSAvTW9kRGF0
ZSAoRDoyMDAwMDEwMTAwMDAwMCswMCcwMCcpIC9Qcm9kdWNlciAoUmVwb3J0TGFiIFBERiBMaWJy
YXJ5IC0gXChvcGVuc291cmNlXCkpIAogIC9TdWJqZWN0ICh1bnNwZWNpZmllZCkgL1RpdGxlICh1
bnRpdGxlZCkgL1RyYXBwZWQgL0ZhbHNlCj4+CmVuZG9iago2IDAgb2JqCjw8Ci9Db3VudCAxIC9L
aWRzIFsgMyAwIFIgXSAvVHlwZSAvUGFnZXMKPj4KZW5kb2JqCjcgMCBvYmoKPDwKL0ZpbHRlciBb
IC9BU0NJSTg1RGVjb2RlIC9GbGF0ZURlY29kZSBdIC9MZW5ndGggMTU3Cj4+CnN0cmVhbQpHYXIn
IjVta0xgJGo/JEZgUCtUczw3YDtGNj89UWc8QmhtciZGKk5sckNWJk04aGYrLVpcKWRTaz03Rlko
I1dnZE48MnUwKWozMXMqazMnb21YQWRdNSVDRG0kJlRAcXBjKT5cSThbM2hjXFw1VD9dYnVYT1JQ
Sy9rRFFQKjUrcF4lJksoRjVeSFVZXmM3SClYKGNDTGI0KzhiLX4+ZW5kc3RyZWFtCmVuZG9iagp4
cmVmCjAgOAowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwNjEgMDAwMDAgbiAKMDAwMDAwMDA5
MiAwMDAwMCBuIAowMDAwMDAwMTk5IDAwMDAwIG4gCjAwMDAwMDAzOTAgMDAwMDAgbiAKMDAwMDAw
MDQ1OCAwMDAwMCBuIAowMDAwMDAwNzE5IDAwMDAwIG4gCjAwMDAwMDA3NzggMDAwMDAgbiAKdHJh
aWxlcgo8PAovSUQgCls8MWMxNzgxOThmYmRmYTUxYjI1OTk1ZDg5ZDQxMDIwNDM+PDFjMTc4MTk4
ZmJkZmE1MWIyNTk5NWQ4OWQ0MTAyMDQzPl0KJSBSZXBvcnRMYWIgZ2VuZXJhdGVkIFBERiBkb2N1
bWVudCAtLSBkaWdlc3QgKG9wZW5zb3VyY2UpCgovSW5mbyA1IDAgUgovUm9vdCA0IDAgUgovU2l6
ZSA4Cj4+CnN0YXJ0eHJlZgoxMDI1CiUlRU9GCg==
NEWFILE_ASSET
/usr/bin/base64 -D > "$resources/WordBlue.pdf" <<'NEWFILE_ASSET'
JVBERi0xLjQKJZOMi54gUmVwb3J0TGFiIEdlbmVyYXRlZCBQREYgZG9jdW1lbnQgKG9wZW5zb3Vy
Y2UpCjEgMCBvYmoKPDwKL0YxIDIgMCBSIC9GMiAzIDAgUgo+PgplbmRvYmoKMiAwIG9iago8PAov
QmFzZUZvbnQgL0hlbHZldGljYSAvRW5jb2RpbmcgL1dpbkFuc2lFbmNvZGluZyAvTmFtZSAvRjEg
L1N1YnR5cGUgL1R5cGUxIC9UeXBlIC9Gb250Cj4+CmVuZG9iagozIDAgb2JqCjw8Ci9CYXNlRm9u
dCAvSGVsdmV0aWNhLUJvbGQgL0VuY29kaW5nIC9XaW5BbnNpRW5jb2RpbmcgL05hbWUgL0YyIC9T
dWJ0eXBlIC9UeXBlMSAvVHlwZSAvRm9udAo+PgplbmRvYmoKNCAwIG9iago8PAovQ29udGVudHMg
OCAwIFIgL01lZGlhQm94IFsgMCAwIDI0IDI0IF0gL1BhcmVudCA3IDAgUiAvUmVzb3VyY2VzIDw8
Ci9Gb250IDEgMCBSIC9Qcm9jU2V0IFsgL1BERiAvVGV4dCAvSW1hZ2VCIC9JbWFnZUMgL0ltYWdl
SSBdCj4+IC9Sb3RhdGUgMCAvVHJhbnMgPDwKCj4+IAogIC9UeXBlIC9QYWdlCj4+CmVuZG9iago1
IDAgb2JqCjw8Ci9QYWdlTW9kZSAvVXNlTm9uZSAvUGFnZXMgNyAwIFIgL1R5cGUgL0NhdGFsb2cK
Pj4KZW5kb2JqCjYgMCBvYmoKPDwKL0F1dGhvciAoYW5vbnltb3VzKSAvQ3JlYXRpb25EYXRlIChE
OjIwMDAwMTAxMDAwMDAwKzAwJzAwJykgL0NyZWF0b3IgKGFub255bW91cykgL0tleXdvcmRzICgp
IC9Nb2REYXRlIChEOjIwMDAwMTAxMDAwMDAwKzAwJzAwJykgL1Byb2R1Y2VyIChSZXBvcnRMYWIg
UERGIExpYnJhcnkgLSBcKG9wZW5zb3VyY2VcKSkgCiAgL1N1YmplY3QgKHVuc3BlY2lmaWVkKSAv
VGl0bGUgKHVudGl0bGVkKSAvVHJhcHBlZCAvRmFsc2UKPj4KZW5kb2JqCjcgMCBvYmoKPDwKL0Nv
dW50IDEgL0tpZHMgWyA0IDAgUiBdIC9UeXBlIC9QYWdlcwo+PgplbmRvYmoKOCAwIG9iago8PAov
RmlsdGVyIFsgL0FTQ0lJODVEZWNvZGUgL0ZsYXRlRGVjb2RlIF0gL0xlbmd0aCAzNTcKPj4Kc3Ry
ZWFtCkdhcTMjXTVAYHAlLipwLS9zQGUqQ3FwRXFVbmlmRSwzOG9nMCUiQWw3SzEmWDEka0gzXmos
Qy4/U0RdXWZfOWg7XixDQGFCNFNpJTc4QilPSUgiSDVgWGM5NFlUS1owQV1tUj5xaEFJVlBWSj9c
IT49YUJeYEEoV2BrJi49LC9maXNDNjE5MzlHJz9HMWY+OnJhJVlLbzQnX3RwZV4hVEYlLiRlPTAu
a3RYNEQ4VThmLGNXWG5qJGpXUDtvai9vQnUpTWYqYkYtNjdyRjVldTpbWytMPVBAX0NCKDpcWDRk
YCdQZTJyaSdOX1RRJnIiQCw/aSJxJVFQS2IoS1Q3W0YhaG8nRkE1OV1qI0ZFI09BODc9MHBNdWwo
algtKjRqRj4ub1RkP2RRLmMsQjZDWzgxUkVzT1YwbjVoJG9oIWMmbT5CTVJMZkFGZWVqT2lsIzxt
USFBJVEwXSRubTlgYzJWV2R+PmVuZHN0cmVhbQplbmRvYmoKeHJlZgowIDkKMDAwMDAwMDAwMCA2
NTUzNSBmIAowMDAwMDAwMDYxIDAwMDAwIG4gCjAwMDAwMDAxMDIgMDAwMDAgbiAKMDAwMDAwMDIw
OSAwMDAwMCBuIAowMDAwMDAwMzIxIDAwMDAwIG4gCjAwMDAwMDA1MTIgMDAwMDAgbiAKMDAwMDAw
MDU4MCAwMDAwMCBuIAowMDAwMDAwODQxIDAwMDAwIG4gCjAwMDAwMDA5MDAgMDAwMDAgbiAKdHJh
aWxlcgo8PAovSUQgCls8MWMxNzgxOThmYmRmYTUxYjI1OTk1ZDg5ZDQxMDIwNDM+PDFjMTc4MTk4
ZmJkZmE1MWIyNTk5NWQ4OWQ0MTAyMDQzPl0KJSBSZXBvcnRMYWIgZ2VuZXJhdGVkIFBERiBkb2N1
bWVudCAtLSBkaWdlc3QgKG9wZW5zb3VyY2UpCgovSW5mbyA2IDAgUgovUm9vdCA1IDAgUgovU2l6
ZSA5Cj4+CnN0YXJ0eHJlZgoxMzQ3CiUlRU9GCg==
NEWFILE_ASSET
/usr/bin/base64 -D > "$resources/ZipArchive.pdf" <<'NEWFILE_ASSET'
JVBERi0xLjQKJZOMi54gUmVwb3J0TGFiIEdlbmVyYXRlZCBQREYgZG9jdW1lbnQgKG9wZW5zb3Vy
Y2UpCjEgMCBvYmoKPDwKL0YxIDIgMCBSCj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9CYXNlRm9udCAv
SGVsdmV0aWNhIC9FbmNvZGluZyAvV2luQW5zaUVuY29kaW5nIC9OYW1lIC9GMSAvU3VidHlwZSAv
VHlwZTEgL1R5cGUgL0ZvbnQKPj4KZW5kb2JqCjMgMCBvYmoKPDwKL0NvbnRlbnRzIDcgMCBSIC9N
ZWRpYUJveCBbIDAgMCAyNCAyNCBdIC9QYXJlbnQgNiAwIFIgL1Jlc291cmNlcyA8PAovRm9udCAx
IDAgUiAvUHJvY1NldCBbIC9QREYgL1RleHQgL0ltYWdlQiAvSW1hZ2VDIC9JbWFnZUkgXQo+PiAv
Um90YXRlIDAgL1RyYW5zIDw8Cgo+PiAKICAvVHlwZSAvUGFnZQo+PgplbmRvYmoKNCAwIG9iago8
PAovUGFnZU1vZGUgL1VzZU5vbmUgL1BhZ2VzIDYgMCBSIC9UeXBlIC9DYXRhbG9nCj4+CmVuZG9i
ago1IDAgb2JqCjw8Ci9BdXRob3IgKGFub255bW91cykgL0NyZWF0aW9uRGF0ZSAoRDoyMDAwMDEw
MTAwMDAwMCswMCcwMCcpIC9DcmVhdG9yIChhbm9ueW1vdXMpIC9LZXl3b3JkcyAoKSAvTW9kRGF0
ZSAoRDoyMDAwMDEwMTAwMDAwMCswMCcwMCcpIC9Qcm9kdWNlciAoUmVwb3J0TGFiIFBERiBMaWJy
YXJ5IC0gXChvcGVuc291cmNlXCkpIAogIC9TdWJqZWN0ICh1bnNwZWNpZmllZCkgL1RpdGxlICh1
bnRpdGxlZCkgL1RyYXBwZWQgL0ZhbHNlCj4+CmVuZG9iago2IDAgb2JqCjw8Ci9Db3VudCAxIC9L
aWRzIFsgMyAwIFIgXSAvVHlwZSAvUGFnZXMKPj4KZW5kb2JqCjcgMCBvYmoKPDwKL0ZpbHRlciBb
IC9BU0NJSTg1RGVjb2RlIC9GbGF0ZURlY29kZSBdIC9MZW5ndGggNTA5Cj4+CnN0cmVhbQpHYXMy
R2JBSjdSJHE5cGUkRWdeQzc3bCE9KV4kUytGT2czdUtJL3U9cCotIihJZV06bSU1XWFJYm9CP2VR
UDs7KE0iMmQ7YzgzOHIkJT11TTprSS4oOnIqNDJoc2JecCJNXEtbYko5XHVbZ1xYLTA6Q2JZMisz
Wi5xJi1DbEkiaSJDYmBGTnApNyEhZEF0LGdvY0JvSEc6SVhVWVJrbDJxMWtoVkVsbmwsM21fI05u
IVMpaEhDTTM7Vm5EI2pcZS5eXVVqMjNBN0MzRmQ3Uk9OcypxZyU3MShEdGUsZi1DWyVKWCI3Rm5J
SnFJQT9qbTJmLkkiVVJaY0FmLS9WWGVIY2dHKzhgKSM4T04pQWZMMyciOVNNbz5oPk5yODkvQ0Ro
QGJgcDgtLmE2ZyVjZj84XE1Gai5pNWRibW9FRVpRLzlmTzMuPElPYihgdD9GQSJfMTk9KlUqLzlI
N08tL0I4M20nLVI/Q1RMODYxclBbOz5HRl9GRkI6X087WykidU47RDZTSywpUmBqOWdQb2ZBQE48
KyMkJGMyUWdVJDYoWyoyMUo4dCZyQ1wsVyVYRy1gUTBJUEZJOVl1PT9JKiRIbV09WnVyUmwoQzVP
YHVVLl9OQ1MuUUpWcUVqL2tPJTdjLSpvamVUK2RVcTNVOm5iX2gyRiJgK0xsJE5+PmVuZHN0cmVh
bQplbmRvYmoKeHJlZgowIDgKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDYxIDAwMDAwIG4g
CjAwMDAwMDAwOTIgMDAwMDAgbiAKMDAwMDAwMDE5OSAwMDAwMCBuIAowMDAwMDAwMzkwIDAwMDAw
IG4gCjAwMDAwMDA0NTggMDAwMDAgbiAKMDAwMDAwMDcxOSAwMDAwMCBuIAowMDAwMDAwNzc4IDAw
MDAwIG4gCnRyYWlsZXIKPDwKL0lEIApbPDFjMTc4MTk4ZmJkZmE1MWIyNTk5NWQ4OWQ0MTAyMDQz
PjwxYzE3ODE5OGZiZGZhNTFiMjU5OTVkODlkNDEwMjA0Mz5dCiUgUmVwb3J0TGFiIGdlbmVyYXRl
ZCBQREYgZG9jdW1lbnQgLS0gZGlnZXN0IChvcGVuc291cmNlKQoKL0luZm8gNSAwIFIKL1Jvb3Qg
NCAwIFIKL1NpemUgOAo+PgpzdGFydHhyZWYKMTM3NwolJUVPRgo=
NEWFILE_ASSET
touch "$resources/blank.txt"
print '正在编译访达扩展…'
flags=(-fobjc-arc -mmacosx-version-min=12.0 -framework AppKit -framework FinderSync)
/usr/bin/xcrun clang "${flags[@]}" "$stage/Core.m" "$stage/Menu.m" -Xlinker -e -Xlinker _NSExtensionMain -o "$ext/Contents/MacOS/NewFileMenu"
/usr/bin/xcrun clang "${flags[@]}" "$stage/Host.m" "$stage/Editor.m" -o "$app/Contents/MacOS/NewFile"
/usr/bin/codesign --force --sign - --entitlements "$stage/menu-entitlements.plist" "$ext"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/xcrun clang "$stage/Publish.c" -o "$stage/publish"
"$stage/publish" "$operation" "$app" "$target"
if [[ $mode == install ]]; then
    lsreg=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    register_app() {
        "$lsreg" -f "$target" && /usr/bin/pluginkit -a "$target/Contents/PlugIns/NewFileMenu.appex"
    }
    if ! register_app; then
        if [[ $operation == upgrade ]]; then
            "$stage/publish" upgrade "$app" "$target"
            register_app || true
            print -u2 '扩展注册失败，已还原先前的版本。'
        fi
        exit 1
    fi
    if [[ $operation == upgrade ]]; then
        /usr/bin/pkill -TERM -u "$UID" -f '/访达新建[.]app/Contents/PlugIns/NewFileMenu[.]appex/Contents/MacOS/NewFileMenu([[:space:]]|$)' || true
    fi
    /usr/bin/open -n "$target"
fi
print "访达新建 1.5 已就绪：$target"
