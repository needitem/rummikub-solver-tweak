// rkreader — runtime IL2CPP recon for Rummikub (com.rummikubfree).
//
// Own-device analysis only. Injects into the game, resolves the exported
// il2cpp_* runtime API via dlsym, waits for the managed domain to come up, then
// dumps the Assembly-CSharp class/field map to a log so we can locate the tile
// model and the rack/board collections. Read-only: it does NOT modify game
// state. NOTE: online competition modes may have anti-cheat — test offline / vs
// AI to avoid risking the account.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <pthread.h>
#import <mach-o/dyld.h>
#import "rksolver.h"   // rk_solve_ex(): Den Hertog-Hulshof DP, validated vs oracle

// ---- Standalone (non-jailbroken) shims ----
// Injected into a re-signed IPA there is no ElleKit, so the one Substrate entry
// point this tweak still needs has to come from somewhere else: MSHookMessageEx,
// what logos %hook compiles down to. Hooking an ObjC method is something the ObjC
// runtime does natively, so we implement it here — and with that the dylib carries
// no undefined Substrate symbol, which would otherwise make dyld refuse to load it.
//
// Nothing needs MSHookFunction (inline native hooking) any more; see
// installCaptureHook for why the native hooks were dropped on both builds.
#if RK_STANDALONE
#import <objc/runtime.h>

// Leaves a trail in the app's own Documents so a launch failure can be diagnosed
// on a device with no SSH — the container is readable over devicectl. Only the
// latest launch is kept: the first stage ("ctor") starts the file over, so the
// last line shows how far that launch got.
static void rkBoot(const char *stage) {
    @autoreleasepool {
        NSString *p = [[NSHomeDirectory() stringByAppendingPathComponent:@"Documents"]
                        stringByAppendingPathComponent:@"rk_boot.log"];
        NSString *line = [NSString stringWithFormat:@"%.3f %s\n",
                          [NSDate date].timeIntervalSince1970, stage];
        NSFileHandle *fh = strcmp(stage, "ctor") == 0 ? nil : [NSFileHandle fileHandleForWritingAtPath:p];
        if (!fh) { [line writeToFile:p atomically:NO encoding:NSUTF8StringEncoding error:nil]; return; }
        @try { [fh seekToEndOfFile]; [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; }
        @finally { [fh closeFile]; }
    }
}

extern "C" void MSHookMessageEx(Class cls, SEL sel, IMP hook, IMP *old) {
    if (old) *old = NULL;
    if (!cls || !sel) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    // A class that merely inherits the method gets its own implementation, and
    // %orig then falls through to the inherited one; otherwise swap in place.
    if (class_addMethod(cls, sel, hook, method_getTypeEncoding(m))) {
        if (old) *old = method_getImplementation(m);
    } else {
        IMP prev = method_setImplementation(m, hook);
        if (old) *old = prev;
    }
}
#else
#define rkBoot(x) ((void)0)
#endif

// ---- AppLovin MAX ad classes (minimal decls for hooking) ----
@interface MAInterstitialAd : NSObject @end
@interface MAAppOpenAd : NSObject @end
@interface MARewardedAd : NSObject @end
@interface MAAdView : UIView @end

// ---- il2cpp API (resolved at runtime) ----
typedef void*        (*t_domain_get)(void);
typedef void*        (*t_thread_attach)(void*);
typedef void**       (*t_domain_get_assemblies)(void*, size_t*);
typedef const void*  (*t_assembly_get_image)(const void*);
typedef const char*  (*t_image_get_name)(const void*);
typedef size_t       (*t_image_get_class_count)(const void*);
typedef const void*  (*t_image_get_class)(const void*, size_t);
typedef const char*  (*t_class_get_name)(void*);
typedef const char*  (*t_class_get_namespace)(void*);
typedef void*        (*t_class_get_fields)(void*, void**);
typedef const char*  (*t_field_get_name)(void*);
typedef size_t       (*t_field_get_offset)(void*);
typedef int          (*t_field_get_flags)(void*);
typedef void*        (*t_field_get_type)(void*);
typedef char*        (*t_type_get_name)(void*);
typedef void*        (*t_class_from_name)(const void*, const char*, const char*);
typedef const void*  (*t_class_get_methods)(void*, void**);
typedef const char*  (*t_method_get_name)(const void*);
typedef unsigned     (*t_method_get_param_count)(const void*);
typedef void*        (*t_method_get_return_type)(const void*);
typedef void*        (*t_method_get_param)(const void*, unsigned);
typedef unsigned     (*t_method_get_flags)(const void*, unsigned*);
typedef void         (*t_il2cpp_free)(void*);
typedef void*        (*t_class_get_method_from_name)(void*, const char*, int);
typedef size_t       (*t_array_length)(void*);
typedef uint16_t*    (*t_string_chars)(void*);
typedef int          (*t_string_length)(void*);
typedef void*        (*t_runtime_invoke)(const void*, void*, void**, void**);
typedef void*        (*t_class_get_type)(void*);
typedef void*        (*t_type_get_object)(void*);
typedef const void*  (*t_class_from_name2)(const void*, const char*, const char*);
typedef void*        (*t_object_new)(void*);
typedef void*        (*t_object_get_class)(void*);
typedef void*        (*t_class_get_nested_types)(void*, void**);
typedef void*        (*t_class_from_type)(void*);
typedef bool         (*t_class_is_valuetype)(void*);
typedef int          (*t_type_get_type)(void*);
typedef void*        (*t_class_get_parent)(void*);
typedef void*        (*t_string_new)(const char*);
typedef void         (*t_field_static_get_value)(void*, void*);

static t_domain_get            f_domain_get;
static t_thread_attach         f_thread_attach;
static t_domain_get_assemblies f_domain_get_assemblies;
static t_assembly_get_image    f_assembly_get_image;
static t_image_get_name        f_image_get_name;
static t_image_get_class_count f_image_get_class_count;
static t_image_get_class       f_image_get_class;
static t_class_get_name        f_class_get_name;
static t_class_get_namespace   f_class_get_namespace;
static t_class_get_fields      f_class_get_fields;
static t_field_get_name        f_field_get_name;
static t_field_get_offset      f_field_get_offset;
static t_field_get_flags       f_field_get_flags;
static t_field_get_type        f_field_get_type;
static t_type_get_name         f_type_get_name;
static t_class_from_name        f_class_from_name;
static t_class_get_methods      f_class_get_methods;
static t_method_get_name        f_method_get_name;
static t_method_get_param_count f_method_get_param_count;
static t_method_get_return_type f_method_get_return_type;
static t_method_get_param       f_method_get_param;
static t_method_get_flags       f_method_get_flags;
static t_il2cpp_free            f_free;
static t_class_get_method_from_name f_class_get_method_from_name;
static t_array_length           f_array_length;
static t_string_chars           f_string_chars;
static t_string_length          f_string_length;
static t_runtime_invoke         f_runtime_invoke;
static t_class_get_type         f_class_get_type;
static t_type_get_object        f_type_get_object;
static t_object_new             f_object_new;
static t_object_get_class       f_object_get_class;
// Optional: used only to locate Card.CardValue and its layout (resolveOffsets);
// none of them is required, so none is in missingSyms.
static t_class_get_nested_types f_class_get_nested_types;
static t_class_from_type        f_class_from_type;
static t_class_is_valuetype     f_class_is_valuetype;
static t_type_get_type          f_type_get_type;
// Optional: AUTO's turn handling (whose turn, first meld, the end-of-turn move).
// Without them AUTO cannot tell whose turn it is, so it never acts.
static t_class_get_parent       f_class_get_parent;
static t_string_new             f_string_new;
static t_field_static_get_value f_field_static_get_value;
static const void *gAsmImg = NULL;   // Assembly-CSharp.dll
static const void *gCoreImg = NULL;  // UnityEngine.CoreModule.dll

// Sandboxed App Store apps can't write to /var/mobile; log inside the app's own
// container (always writable) and read it back as root over SSH.

// Handle to UnityFramework, obtained via RTLD_NOLOAD (no load is triggered, so
// there is no dyld-lock deadlock racing the app's own load of the framework).
static void *gUnity = NULL;
#define SYM(v, name) v = (typeof(v))dlsym(gUnity ? gUnity : RTLD_DEFAULT, name)

static BOOL resolveAPI(void) {
    SYM(f_domain_get, "il2cpp_domain_get");
    SYM(f_thread_attach, "il2cpp_thread_attach");
    SYM(f_domain_get_assemblies, "il2cpp_domain_get_assemblies");
    SYM(f_assembly_get_image, "il2cpp_assembly_get_image");
    SYM(f_image_get_name, "il2cpp_image_get_name");
    SYM(f_image_get_class_count, "il2cpp_image_get_class_count");
    SYM(f_image_get_class, "il2cpp_image_get_class");
    SYM(f_class_get_name, "il2cpp_class_get_name");
    SYM(f_class_get_namespace, "il2cpp_class_get_namespace");
    SYM(f_class_get_fields, "il2cpp_class_get_fields");
    SYM(f_field_get_name, "il2cpp_field_get_name");
    SYM(f_field_get_offset, "il2cpp_field_get_offset");
    SYM(f_field_get_flags, "il2cpp_field_get_flags");
    SYM(f_field_get_type, "il2cpp_field_get_type");
    SYM(f_type_get_name, "il2cpp_type_get_name");
    SYM(f_class_from_name, "il2cpp_class_from_name");
    SYM(f_class_get_methods, "il2cpp_class_get_methods");
    SYM(f_method_get_name, "il2cpp_method_get_name");
    SYM(f_method_get_param_count, "il2cpp_method_get_param_count");
    SYM(f_method_get_return_type, "il2cpp_method_get_return_type");
    SYM(f_method_get_param, "il2cpp_method_get_param");
    SYM(f_method_get_flags, "il2cpp_method_get_flags");
    SYM(f_free, "il2cpp_free");
    SYM(f_class_get_method_from_name, "il2cpp_class_get_method_from_name");
    SYM(f_array_length, "il2cpp_array_length");
    SYM(f_string_chars, "il2cpp_string_chars");
    SYM(f_string_length, "il2cpp_string_length");
    SYM(f_runtime_invoke, "il2cpp_runtime_invoke");
    SYM(f_class_get_type, "il2cpp_class_get_type");
    SYM(f_type_get_object, "il2cpp_type_get_object");
    SYM(f_object_new, "il2cpp_object_new");
    SYM(f_object_get_class, "il2cpp_object_get_class");
    SYM(f_class_get_nested_types, "il2cpp_class_get_nested_types");
    SYM(f_class_from_type, "il2cpp_class_from_type");
    if (!f_class_from_type) SYM(f_class_from_type, "il2cpp_class_from_il2cpp_type");
    SYM(f_class_is_valuetype, "il2cpp_class_is_valuetype");
    SYM(f_type_get_type, "il2cpp_type_get_type");
    SYM(f_class_get_parent, "il2cpp_class_get_parent");
    SYM(f_string_new, "il2cpp_string_new");
    SYM(f_field_static_get_value, "il2cpp_field_static_get_value");
    return f_domain_get && f_thread_attach && f_domain_get_assemblies &&
           f_assembly_get_image && f_image_get_name && f_image_get_class_count &&
           f_image_get_class && f_class_get_name && f_class_get_namespace &&
           f_class_get_fields && f_field_get_name && f_field_get_offset &&
           f_field_get_flags && f_field_get_type && f_type_get_name;
}

static NSString *missingSyms(void) {
    NSMutableArray *m = [NSMutableArray array];
    #define CHK(v) if(!v)[m addObject:@#v]
    CHK(f_domain_get);CHK(f_thread_attach);CHK(f_domain_get_assemblies);CHK(f_assembly_get_image);
    CHK(f_image_get_name);CHK(f_image_get_class_count);CHK(f_image_get_class);CHK(f_class_get_name);
    CHK(f_class_get_namespace);CHK(f_class_get_fields);CHK(f_field_get_name);CHK(f_field_get_offset);
    CHK(f_field_get_flags);CHK(f_field_get_type);CHK(f_type_get_name);
    #undef CHK
    return [m componentsJoinedByString:@","];
}

// Does the (lowercased) class name look game-model relevant?
static BOOL interesting(const char *nm) {
    if (!nm) return NO;
    if (nm[0] == '<') return NO;               // skip compiler-generated state machines
    NSString *n = [[NSString stringWithUTF8String:nm] lowercaseString];
    for (NSString *k in @[@"gamestate", @"gamelogic", @"gamemanager", @"gameplay",
                          @"rummikub", @"board", @"rack", @"deck", @"pool",
                          @"match", @"session", @"gameserver", @"gamemodel",
                          @"turn", @"gamedata"])
        if ([n containsString:k]) return YES;
    return NO;
}

static void dumpClass(void *klass) {
    const char *nm = f_class_get_name(klass);
    if (!nm || nm[0] == '<') return;
    const char *ns = f_class_get_namespace ? f_class_get_namespace(klass) : "";

    // Field name + offset + static flag only. We deliberately do NOT resolve
    // field TYPE names — il2cpp_type_get_name crashes on some generic/complex
    // field types, and offsets are what we need to read values later.
    void *iter = NULL, *field; int guard = 0;
    while ((field = f_class_get_fields(klass, &iter)) && guard++ < 256) {
        const char *fn = f_field_get_name(field);
        size_t off = f_field_get_offset ? f_field_get_offset(field) : 0;
        int flags = f_field_get_flags ? f_field_get_flags(field) : 0;
        BOOL isStatic = (flags & 0x10) != 0;   // FIELD_ATTRIBUTE_STATIC

    }
}

// Grab a handle to UnityFramework ONLY if it is already loaded (RTLD_NOLOAD).
// This never triggers a load, so it cannot deadlock against the app's own
// concurrent load of the framework during startup.
static void tryGrabUnityHandle(void) {
    if (gUnity) return;
    NSString *fw = [[[NSBundle mainBundle] bundlePath]
        stringByAppendingPathComponent:@"Frameworks/UnityFramework.framework/UnityFramework"];
    gUnity = dlopen(fw.fileSystemRepresentation, RTLD_NOLOAD);
}

// Deep dump of one named class: field types + method signatures. Used only for
// well-behaved game-data classes (safe for type_get_name).
// ================= Card reader =================
//
// RmkbGameData layout (from recon):
//   0xa0 Cards            : Card[]           (all 106 tiles)
//   0xb0 BoardCards       : List<Card>
//   0xc0 CardsByPlayerID  : Dictionary<string,List<Card>>
// Card / CardValue / TileContainer / RmkbGameView3D / RmkbMovesData field
// offsets are resolved at runtime (OFF struct) — no hardcoded values.

// The live RmkbGameView3D. Found with Unity's own FindObjectsOfTypeAll (see
// rkFindObject / rkGatherTiles) rather than captured by a hook, and it carries
// everything that used to be read out of RmkbGameData: the board rectangle, the
// tile containers, and the move event we fire.
static void *gView = NULL;

// IL2CPP field offsets, resolved at runtime via il2cpp_field_get_offset so the
// tweak survives game updates that change the managed class layout.
// resolved covers the four top-level classes. Card.CardValue is a nested type
// that il2cpp_class_from_name cannot see, so it is resolved on its own (cv*),
// possibly later, from a live tile (rkGatherTiles).
static struct {
    bool resolved;
    bool cvResolved;        // cv_* are valid
    bool cvEmbedded;        // Card.Value is a value type stored inline in Card
    bool cvKindKnown;       // cvEmbedded came from the field's type, not assumed
    char cvHow;             // 'a' by name, 'b' nested type, 'c' field type, 'd' live object
    size_t card_OwnerPlayerID, card_CardID, card_Location;
    size_t card_PositionX, card_PositionY;
    size_t card_MoveType, card_Value;
    size_t cv_Color, cv_NumericValue, cv_IsJoker;
    size_t tc_CardData, tc_CachedTransform, tc_CurrentTargetPosition;
    size_t tc_IsFaceUp;
    size_t tc_CurrentPositionX, tc_CurrentPositionY;
    size_t tc_CurrentLocation;
    size_t gv_Tiles;
    size_t gv_boardGridWidth, gv_boardGridHeight;
    size_t gv_boardGridXOffset, gv_boardGridYOffset;
    size_t md_TargetLocation, md_TargetPositionX, md_TargetPositionY;
    size_t md_PreferredCardToAttatchTo;
    size_t md_MovedCards;
} OFF;

// Capture the RmkbMovesData of every move the game validates, so a manual drag
// shows the exact payload a legal board->board rearrangement carries (tagged MAN)
// next to ours (SYN).
//
// The obvious interception point, FireMoveMadeEvent, cannot be hooked: when the
// game calls it at the end of a real drag, execution lands on the trampoline page
// and dies (SIGBUS/KERN_PROTECTION_FAILURE at an address in no image). Hook the
// validator instead — CheckMoveWithinBoardRange sees the same payload and returns
// a plain bool, so there is no value-type return to corrupt either.


static NSString *decodeString(void *s) {
    if (!s) return @"";
    int len = *(int*)((char*)s + 0x10);
    if (len < 0 || len > 8192) return @"";
    uint16_t *c = (uint16_t*)((char*)s + 0x14);
    return [NSString stringWithCharacters:c length:(NSUInteger)len];
}

// No native hooks are installed any more, on either build.
//
// They existed to capture RmkbGameData (for the board rectangle) and the
// manipulator; the manipulator was never actually used, and the board rectangle is
// now read from RmkbGameView3D, which a plain runtime call can reach. Removing them
// is a straight win:
//   * a match joined in progress never fired the hook, so the board rectangle was
//     unavailable and AUTO refused to run — the view is always populated;
//   * inline hooking is impossible in a re-signed app on stock iOS. Dobby installs
//     the patch happily, but its trampoline lives in memory the kernel will not make
//     executable without the dynamic-codesigning entitlement, so the game died the
//     instant it called a hooked method — the same "trampoline page in no image"
//     SIGBUS this file already recorded for FireMoveMadeEvent on a jailbreak.
// One code path now serves both builds.
static void installCaptureHook(const void *img) {
    (void)img;
    rkBoot("native-hooks-not-used");
}

static const void *assemblyCSharpImage(void *domain) {
    size_t nas = 0; void **assemblies = f_domain_get_assemblies(domain, &nas);
    for (size_t a = 0; a < nas; a++) {
        const void *img = f_assembly_get_image(assemblies[a]);
        if (!img) continue;
        const char *iname = f_image_get_name ? f_image_get_name(img) : NULL;
        if (iname && strcmp(iname, "Assembly-CSharp.dll") == 0) return img;
    }
    return NULL;
}

static void ensureHooksMainThread(void);   // defined below

// Hook installation used to run on this background thread, walking il2cpp as soon
// as the symbols resolved. On some launches the runtime is still building its
// tables at that moment and il2cpp_domain_get()/domain_get_assemblies() fault
// (EXC_BAD_ACCESS near null), killing the game seconds after launch — which is
// what happened when a manual rearrange was attempted right after installing.
// Touch il2cpp only from the main thread, well after the app is up and running,
// and retry until it takes.
static void reconThread(void) {

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __block int tries = 0;
        [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:YES block:^(NSTimer *tm) {
            tries++;
            // Only reach into the runtime while the app is actually foreground-active;
            // that is the cheapest proxy we have for "Unity finished starting".
            if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
                if (tries > 200) [tm invalidate];
                return;
            }
            ensureHooksMainThread();
            if (gAsmImg || tries > 200) {
                [tm invalidate];

            }
        }];
    });
}

static void *reconEntry(void *unused) { @autoreleasepool { reconThread(); } return NULL; }

// ================= Ad suppression (AppLovin MAX) =================
// Blocks fullscreen interstitials, app-open ads and banners by no-op'ing the
// SDK's public show/load entry points. Rewarded ads are intentionally left
// intact (blocking them would also withhold the in-game reward they grant).

%group ALHooks
%hook MAInterstitialAd
- (void)showAd { }
- (void)showAdForPlacement:(id)p { }
- (void)showAdForPlacement:(id)p customData:(id)c { }
- (void)showAdForPlacement:(id)p customData:(id)c viewController:(id)vc { }
%end
%hook MAAppOpenAd
- (void)showAd { }
- (void)showAdForPlacement:(id)p { }
- (void)showAdForPlacement:(id)p customData:(id)c { }
- (void)showAdForPlacement:(id)p customData:(id)c viewController:(id)vc { }
%end
%hook MAAdView
- (void)loadAd { }
%end
%end  // group ALHooks

// Diagnostic: log every modal presentation so we can identify the real ad VC.
// Blocking AppLovin's show methods was not enough: MAX is only the mediation
// layer, and the ad that actually appeared came from Pangle
// (PAGRewardedInterstitialRootViewController in the log) whose entry points we
// never touched. Refuse to present any ad SDK's view controller instead — that
// catches whichever network mediation picks, without needing a hook per SDK.
static BOOL rkIsAdViewController(NSString *cn) {
    static NSArray *marks = nil;
    if (!marks) marks = @[ @"PAG", @"GAD", @"MAX", @"ALInter", @"AppLovin", @"Pangle",
                           @"IronSource", @"Vungle", @"AdColony", @"Mintegral",
                           @"Chartboost", @"Tapjoy", @"Fyber", @"UnityAds", @"Admob" ];
    for (NSString *m in marks) if ([cn rangeOfString:m].location != NSNotFound) return YES;
    return NO;
}

%group VCDiag
%hook UIViewController
- (void)presentViewController:(UIViewController *)vc animated:(BOOL)a completion:(void(^)(void))c {
    NSString *cn = vc ? NSStringFromClass([vc class]) : @"nil";
    if (rkIsAdViewController(cn)) {

        if (c) c();                       // let the caller's completion run
        return;
    }

    %orig(vc, a, c);
}
%end
%end  // group VCDiag

static void adWaitAndInit(void) {
    for (int i = 0; i < 900; i++) { // up to ~90s
        if (NSClassFromString(@"MAInterstitialAd") || NSClassFromString(@"MAAdView")) {
            %init(ALHooks);

            return;
        }
        usleep(100000);
    }

}
static void *adEntry(void *unused) { @autoreleasepool { adWaitAndInit(); } return NULL; }

// ================= Solver bridge =================
// Solver input comes straight from the gathered on-screen tiles (always current,
// reflects sorting/moves; no gGameData capture needed). Must run on the main thread.
//
// RK_MATCH_CORE_BEGIN
enum { RK_ID_CAP_MATCH = 256 };
// Plain C (no ObjC): the solve call and the tile matcher, kept free of Foundation
// so a host test can include this region verbatim.
//
// RKPickTile is one gathered tile, reduced to what solving and matching read. A
// pick array holds only the tiles the solver sees, in gather order: board tiles
// (loc 2) and MY rack tiles (loc 1 and "mine"). src indexes the tile in the
// gathered NSArray, so a pick maps back to the original dict.
typedef struct {
    int c, n, loc;          // colour 0..3, number 1..13, CardLocation (1 rack, 2 board)
    int gx, gy;             // grid cell; read only for board tiles (else 0)
    unsigned char j;        // joker
    unsigned char used;     // taken by rkPickNear in the current pass
    int src;                // index in the gathered tile array
} RKPickTile;

// Board tiles are must-use, my rack tiles are extra. Out-of-range faces are not
// counted. Returns rk_solve_ex's value (rack tiles placed, -1 if infeasible).
// allJokers: my rack jokers must go down too, as board jokers do. rk_solve_ex
// maximises numbered tiles, so with jokers optional it leaves a rack joker that
// adds no numbered tile on the rack; a go-out check needs them all placed.
static int rkSolveTilesEx(const RKPickTile *t, int nt, int allJokers, RKResult *out) {
    int board[NCOL][NNUM + 1], rack[NCOL][NNUM + 1];
    memset(board, 0, sizeof(board)); memset(rack, 0, sizeof(rack));
    int jb = 0, jr = 0;
    for (int i = 0; i < nt; i++) {
        const int color = t[i].c, num = t[i].n;
        const int ok = color >= 0 && color < NCOL && num >= 1 && num <= NNUM;
        if (t[i].loc == 2) {
            if (t[i].j) jb++; else if (ok) board[color][num]++;
        } else if (t[i].loc == 1) {
            if (t[i].j) jr++; else if (ok) rack[color][num]++;
        }
    }
    return allJokers ? rk_solve_ex(board, rack, jb + jr, 0, out) : rk_solve_ex(board, rack, jb, jr, out);
}

static int rkSolveTiles(const RKPickTile *t, int nt, RKResult *out) {
    return rkSolveTilesEx(t, nt, 0, out);
}

// Could these picks come from a real game? Every numbered tile has a face on the
// 4x13 grid, and the set holds 2 jokers (more than 4 is never real). otherJokers:
// jokers among the gathered tiles that are not in t. Tiles read at wrong offsets
// fail this (garbage faces, or nearly every tile a joker); solving them is noise.
static int rkTilesPlausible(const RKPickTile *t, int nt, int otherJokers) {
    int jokers = otherJokers;
    for (int i = 0; i < nt; i++) {
        if (t[i].j) { jokers++; continue; }
        if (t[i].c < 0 || t[i].c >= NCOL || t[i].n < 1 || t[i].n > NNUM) return 0;
    }
    return jokers <= 4;
}

// Choose a physical tile for a solver slot. Rummikub has two of every tile, so a
// value can match two copies; picking the wrong one makes a set that is already
// correct on the board move for nothing, or leaves two sets fighting over the
// same value and the run stalls. Rule, over unused candidates in pool order:
//   1. a board copy that continues `after` on the board (same row, next column;
//      only when `after` is itself on the board) wins at once;
//   2. else the first board copy;
//   3. else the first copy anywhere.
// joker != 0 matches any joker (c, n ignored). after is a pool index or -1.
// Marks the chosen tile used and returns its pool index, or -1.
static int rkPickAdjacent(RKPickTile *pool, int nPool, int c, int n, int joker, int neighbor, int dx) {
    int ar = INT_MIN, ax = INT_MIN;
    if (neighbor >= 0 && neighbor < nPool && pool[neighbor].loc == 2) { ar = pool[neighbor].gy; ax = pool[neighbor].gx; }
    const int nx = (int)((unsigned)ax + (unsigned)dx);    // wrap-around safe, no UB
    int board = -1, any = -1;
    for (int i = 0; i < nPool; i++) {
        const RKPickTile *t = &pool[i];
        if (t->used) continue;
        if (joker) { if (!t->j) continue; }
        else if (t->j || t->c != c || t->n != n) continue;
        const int onBoard = t->loc == 2;
        if (onBoard && ar != INT_MIN && t->gy == ar && t->gx == nx) { pool[i].used = 1; return i; }
        if (onBoard && board < 0) board = i;
        if (any < 0) any = i;
    }
    const int best = board >= 0 ? board : any;
    if (best >= 0) pool[best].used = 1;
    return best;
}

static int rkPickNear(RKPickTile *pool, int nPool, int c, int n, int joker, int after) {
    return rkPickAdjacent(pool, nPool, c, n, joker, after, 1);
}

// My rack tiles out of a pick array, in order (the pool the overlay rings from).
static int rkRackPool(const RKPickTile *all, int n, RKPickTile *out) {
    int k = 0;
    for (int i = 0; i < n; i++) if (all[i].loc == 1) { out[k] = all[i]; out[k].used = 0; k++; }
    return k;
}

// The rack tiles to ring: one pick per entry of r->place, in its order (colour,
// then number). Writes pool indices of the tiles found to out[0..cap).
static int rkPickPlace(const RKResult *r, RKPickTile *pool, int nPool, int *out, int cap) {
    int k = 0;
    for (int q = 0; q < r->nPlace && q < RK_MAX_PLACE; q++) {
        const RKTile *p = &r->place[q];
        if (p->color < 0 || p->color >= NCOL) continue;
        const int i = rkPickNear(pool, nPool, p->color, p->num, 0, -1);
        if (i >= 0 && k < cap) out[k++] = i;
    }
    return k;
}

// Concrete tiles for every solver set, in r->sets order. Per set, each slot takes
// one tile with rkPickNear, chained on the last tile found (a slot with no match
// is skipped); a set is kept only with >= 3 tiles. Tiles taken for a dropped set
// stay used. A run's real tile at slot q asks for number base + q, base being the
// first real tile's number minus its slot (= the run's start). Set s is written to
// idx[off[s] .. off[s] + len[s]) as pool indices. Returns the sets kept.
// Board block of every pool tile: tiles on one row in consecutive cells share an id
// (blank or row change ends a block); rack tiles get -1. blk[] has nPool entries.
static int rkBlockIds(const RKPickTile *pool, int nPool, int *blk) {
    int nb = 0;
    for (int i = 0; i < nPool; i++) blk[i] = -1;
    for (int i = 0; i < nPool; i++) {
        if (pool[i].loc != 2 || blk[i] >= 0) continue;
        // walk left to the block's first tile, then label rightwards
        int x = pool[i].gx, y = pool[i].gy, found = 1;
        while (found) {
            found = 0;
            for (int k = 0; k < nPool; k++)
                if (pool[k].loc == 2 && pool[k].gy == y && pool[k].gx == x - 1) { x--; found = 1; break; }
        }
        for (found = 1; found; x++) {
            found = 0;
            for (int k = 0; k < nPool; k++)
                if (pool[k].loc == 2 && pool[k].gy == y && pool[k].gx == x) { blk[k] = nb; found = 1; }
        }
        nb++;
    }
    return nb;
}

// Slot q of set x as (colour, number, joker); run numbers follow the set's start.
static void rkSlot(const RKSet *x, int q, int *c, int *n, int *j) {
    const RKTile *t = &x->t[q];
    *j = t->joker;
    if (x->kind == RK_SET_RUN) { *c = x->color & 3; *n = x->num + q; }
    else                       { *c = t->color & 3; *n = x->num; }
}

// Pass 1: a solver set whose tiles already stand on the board as one whole block
// (nothing else in that block) keeps exactly those tiles. Runs must match slot by
// slot in cell order (a joker stands where it stands); groups in any order. On a
// match the block's pool indices go to got[] in cell order and are marked used.
static int rkClaimBlock(const RKSet *x, int nt, RKPickTile *pool, int nPool,
                        const int *blk, int nb, int *got) {
    for (int b = 0; b < nb; b++) {
        int mem[NNUM], m = 0, clash = 0;
        for (int i = 0; i < nPool; i++)
            if (blk[i] == b) { if (m >= nt || pool[i].used) { clash = 1; break; } mem[m++] = i; }
        if (clash || m != nt) continue;
        for (int a = 1; a < m; a++)                       // cell order
            for (int k = a; k > 0 && pool[mem[k]].gx < pool[mem[k - 1]].gx; k--) {
                int t = mem[k]; mem[k] = mem[k - 1]; mem[k - 1] = t;
            }
        int ok = 1;
        if (x->kind == RK_SET_RUN) {
            for (int q = 0; q < nt && ok; q++) {
                int c, n, j; rkSlot(x, q, &c, &n, &j);
                const RKPickTile *t = &pool[mem[q]];
                ok = j ? t->j : (!t->j && t->c == c && t->n == n);
            }
        } else {
            unsigned char taken[NNUM] = { 0 };
            for (int q = 0; q < nt && ok; q++) {
                int c, n, j, hit = 0; rkSlot(x, q, &c, &n, &j);
                for (int k = 0; k < m && !hit; k++) {
                    const RKPickTile *t = &pool[mem[k]];
                    if (!taken[k] && (j ? t->j : (!t->j && t->c == c && t->n == n))) { taken[k] = 1; hit = 1; }
                }
                ok = hit;
            }
        }
        if (!ok) continue;
        for (int k = 0; k < m; k++) { pool[mem[k]].used = 1; got[k] = mem[k]; }
        return m;
    }
    return 0;
}

// Validate whether board block `b` (from rkBlockIds) is already a legal Rummikub
// set sitting in strictly consecutive cells on one row. If so, fills *out and returns 1.
static int rkParseBoardBlock(const RKPickTile *pool, int nPool, const int *blk, int b, RKSet *out) {
    int mem[NNUM], m = 0;
    for (int i = 0; i < nPool; i++) {
        if (blk[i] != b) continue;
        if (m >= NNUM) return 0;
        mem[m++] = i;
    }
    if (m < 3) return 0;
    for (int a = 1; a < m; a++)
        for (int k = a; k > 0 && pool[mem[k]].gx < pool[mem[k - 1]].gx; k--) {
            int t = mem[k]; mem[k] = mem[k - 1]; mem[k - 1] = t;
        }
    for (int k = 1; k < m; k++) {
        if (pool[mem[k]].gy != pool[mem[0]].gy || pool[mem[k]].gx != pool[mem[k - 1]].gx + 1) return 0;
    }
    // Try RUN
    int q0 = -1;
    for (int q = 0; q < m; q++) if (!pool[mem[q]].j) { q0 = q; break; }
    if (q0 < 0) return 0;
    {
        const int c0 = pool[mem[q0]].c;
        const int base = pool[mem[q0]].n - q0;
        int ok = (c0 >= 0 && c0 < NCOL && base >= 1 && base + m - 1 <= NNUM);
        for (int q = 0; q < m && ok; q++) {
            const RKPickTile *t = &pool[mem[q]];
            if (!t->j && (t->c != c0 || t->n != base + q)) ok = 0;
        }
        if (ok) {
            memset(out, 0, sizeof *out);
            out->kind = RK_SET_RUN; out->n = (unsigned char)m;
            out->color = (signed char)c0; out->num = (unsigned char)base;
            for (int q = 0; q < m; q++) {
                out->t[q].color = (signed char)c0;
                out->t[q].num = (unsigned char)(base + q);
                out->t[q].joker = pool[mem[q]].j ? 1 : 0;
            }
            return 1;
        }
    }
    // Try GROUP (3 or 4 tiles, same number, distinct colours)
    if (m == 3 || m == 4) {
        const int num0 = pool[mem[q0]].n;
        unsigned cmask = 0; int ok = (num0 >= 1 && num0 <= NNUM), nj = 0;
        for (int q = 0; q < m && ok; q++) {
            const RKPickTile *t = &pool[mem[q]];
            if (t->j) { nj++; continue; }
            if (t->n != num0 || t->c < 0 || t->c >= NCOL || (cmask & (1u << t->c))) ok = 0;
            else cmask |= 1u << t->c;
        }
        if (ok) {
            memset(out, 0, sizeof *out);
            out->kind = RK_SET_GROUP; out->n = (unsigned char)m;
            out->color = -1; out->num = (unsigned char)num0;
            int idx = 0;
            for (int c = 0; c < NCOL; c++) if (cmask & (1u << c)) {
                out->t[idx].color = (signed char)c; out->t[idx].num = (unsigned char)num0; out->t[idx].joker = 0; idx++;
            }
            for (int j = 0; j < nj; j++) {
                out->t[idx].color = -1; out->t[idx].num = (unsigned char)num0; out->t[idx].joker = 1; idx++;
            }
            return 1;
        }
    }
    return 0;
}

static int rkCountSetJokers(const RKSet *s) {
    int j = 0;
    for (int q = 0; q < s->n && q < NNUM; q++) if (s->t[q].joker) j++;
    return j;
}

static int rkCountResJokers(const RKResult *r) {
    int j = 0;
    for (int s = 0; s < r->nSets && s < RK_MAX_SETS; s++) j += rkCountSetJokers(&r->sets[s]);
    return j;
}

typedef struct {
    int board[NCOL][NNUM + 1], rack[NCOL][NNUM + 1];
    int jb, jr, allJokers, fullPlaced, fullJokers;
    RKSet intact[RK_MAX_SETS];
    unsigned char locked[RK_MAX_SETS];
    int nIntact, nLocked, lockedJokers;
    RKResult bestRem;
    int hasBestRem;
} RKMinDiffCtx;

static void rkMinDiffApplySet(RKMinDiffCtx *ctx, const RKSet *s, int sign) {
    for (int q = 0; q < s->n && q < NNUM; q++) {
        const RKTile *t = &s->t[q];
        if (t->joker) ctx->jb += sign;
        else if (t->color >= 0 && t->color < NCOL && t->num >= 1 && t->num <= NNUM)
            ctx->board[t->color][t->num] += sign;
    }
}

// Divide-and-conquer locking of intact board sets: locks whole ranges in a single
// solver call whenever doing so preserves exact max rack tiles placed (and jokers).
static void rkMinDiffLockRange(RKMinDiffCtx *ctx, int lo, int hi) {
    int rangeJ = 0, rangeCnt = 0;
    for (int i = lo; i <= hi; i++) {
        if (ctx->locked[i]) continue;
        rkMinDiffApplySet(ctx, &ctx->intact[i], -1);
        rangeJ += rkCountSetJokers(&ctx->intact[i]);
        rangeCnt++;
    }
    if (!rangeCnt) return;
    static RKResult tmp;
    int p = ctx->allJokers
        ? rk_solve_ex(ctx->board, ctx->rack, ctx->jb + ctx->jr, 0, &tmp)
        : rk_solve_ex(ctx->board, ctx->rack, ctx->jb, ctx->jr, &tmp);
    int ok = (p == ctx->fullPlaced) &&
             (ctx->nLocked + rangeCnt + tmp.nSets <= RK_MAX_SETS) &&
             (ctx->lockedJokers + rangeJ + rkCountResJokers(&tmp) >= ctx->fullJokers);
    if (ok) {
        for (int i = lo; i <= hi; i++) ctx->locked[i] = 1;
        ctx->nLocked += rangeCnt;
        ctx->lockedJokers += rangeJ;
        ctx->bestRem = tmp;
        ctx->hasBestRem = 1;
        return;
    }
    // Restore range and split to keep the unaffected intact sets locked.
    for (int i = lo; i <= hi; i++)
        if (!ctx->locked[i]) rkMinDiffApplySet(ctx, &ctx->intact[i], +1);
    if (lo == hi) return;
    int mid = lo + (hi - lo) / 2;
    rkMinDiffLockRange(ctx, lo, mid);
    rkMinDiffLockRange(ctx, mid + 1, hi);
}

// Like rkSolveTilesEx, but preserves as many intact valid board sets as possible
// without sacrificing optimal rack tiles placed (or placed jokers).
static int rkSolveTilesMinDiff(const RKPickTile *t, int nt, int allJokers, RKResult *out) {
    int fullPlaced = rkSolveTilesEx(t, nt, allJokers, out);
    if (fullPlaced < 0 || out->nSets <= 1 || nt <= 0 || nt > RK_ID_CAP_MATCH) return fullPlaced;
    static int blk[RK_ID_CAP_MATCH];
    int nb = rkBlockIds(t, nt, blk);
    if (nb <= 0) return fullPlaced;

    static RKMinDiffCtx ctx;
    memset(&ctx, 0, sizeof ctx);
    for (int b = 0; b < nb && ctx.nIntact < RK_MAX_SETS; b++) {
        if (rkParseBoardBlock(t, nt, blk, b, &ctx.intact[ctx.nIntact])) ctx.nIntact++;
    }
    if (ctx.nIntact <= 0) return fullPlaced;

    for (int i = 0; i < nt; i++) {
        const int c = t[i].c, n = t[i].n;
        const int ok = c >= 0 && c < NCOL && n >= 1 && n <= NNUM;
        if (t[i].loc == 2) {
            if (t[i].j) ctx.jb++; else if (ok) ctx.board[c][n]++;
        } else if (t[i].loc == 1) {
            if (t[i].j) ctx.jr++; else if (ok) ctx.rack[c][n]++;
        }
    }
    ctx.allJokers = allJokers;
    ctx.fullPlaced = fullPlaced;
    ctx.fullJokers = rkCountResJokers(out);

    rkMinDiffLockRange(&ctx, 0, ctx.nIntact - 1);
    if (!ctx.hasBestRem || ctx.nLocked <= 0) return fullPlaced;

    out->placed = ctx.bestRem.placed;
    out->nPlace = ctx.bestRem.nPlace;
    memcpy(out->place, ctx.bestRem.place, sizeof(RKTile) * (size_t)ctx.bestRem.nPlace);
    out->nSets = 0;
    for (int i = 0; i < ctx.nIntact && out->nSets < RK_MAX_SETS; i++)
        if (ctx.locked[i]) out->sets[out->nSets++] = ctx.intact[i];
    for (int s = 0; s < ctx.bestRem.nSets && out->nSets < RK_MAX_SETS; s++)
        out->sets[out->nSets++] = ctx.bestRem.sets[s];
    return out->placed;
}

// Pass 1.5: for a set not already intact on the board, claim its longest contiguous
// on-board sub-run (for RUN) or largest same-block subset (for GROUP) of >= 2 tiles
// before greedy per-slot matching, preventing duplicate copies from causing collisions.
static int rkClaimPartialRun(const RKSet *x, int nt, RKPickTile *pool, int nPool,
                             int *gotSlots, int *bestQOut) {
    int bestLen = 0, bestQ = 0, bestMem[NNUM];
    for (int q = 0; q < nt; q++) {
        int c, n, j; rkSlot(x, q, &c, &n, &j);
        for (int i = 0; i < nPool; i++) {
            const RKPickTile *ti = &pool[i];
            if (ti->used || ti->loc != 2) continue;
            if (j ? !ti->j : (ti->j || ti->c != c || ti->n != n)) continue;
            int mem[NNUM], len = 1;
            mem[0] = i;
            int row = ti->gy, px = ti->gx;
            for (int r = q + 1; r < nt; r++) {
                int rc, rn, rj; rkSlot(x, r, &rc, &rn, &rj);
                int hit = -1;
                for (int k = 0; k < nPool; k++) {
                    const RKPickTile *tk = &pool[k];
                    if (tk->used || tk->loc != 2 || tk->gy != row || tk->gx != px + 1) continue;
                    if (rj ? !tk->j : (tk->j || tk->c != rc || tk->n != rn)) continue;
                    int dup = 0;
                    for (int u = 0; u < len; u++) if (mem[u] == k) { dup = 1; break; }
                    if (!dup) { hit = k; break; }
                }
                if (hit < 0) break;
                mem[len++] = hit;
                px++;
            }
            if (len > bestLen) {
                bestLen = len; bestQ = q;
                for (int u = 0; u < len; u++) bestMem[u] = mem[u];
            }
        }
    }
    if (bestLen < 2) return 0;
    for (int u = 0; u < bestLen; u++) {
        pool[bestMem[u]].used = 1;
        gotSlots[bestQ + u] = bestMem[u];
    }
    *bestQOut = bestQ;
    return bestLen;
}

static int rkClaimPartialGroup(const RKSet *x, int nt, RKPickTile *pool, int nPool,
                               const int *blk, int nb, int *gotOut, unsigned char *slotDone) {
    int bestCnt = 0, bestMem[NNUM], bestSlot[NNUM];
    for (int b = 0; b < nb; b++) {
        int bMem[NNUM], bm = 0;
        for (int i = 0; i < nPool && bm < NNUM; i++)
            if (blk[i] == b && !pool[i].used) bMem[bm++] = i;
        if (bm < 2) continue;
        for (int a = 1; a < bm; a++)
            for (int k = a; k > 0 && pool[bMem[k]].gx < pool[bMem[k - 1]].gx; k--) {
                int t = bMem[k]; bMem[k] = bMem[k - 1]; bMem[k - 1] = t;
            }
        // Try each contiguous sub-segment inside block b (preferring tiles already side-by-side)
        for (int st = 0; st < bm; st++) {
            unsigned char usedSlot[NNUM] = { 0 };
            int curMem[NNUM], curSlot[NNUM], cnt = 0;
            for (int e = st; e < bm; e++) {
                if (e > st && pool[bMem[e]].gx != pool[bMem[e - 1]].gx + 1) break;
                const RKPickTile *t = &pool[bMem[e]];
                int hit = -1;
                for (int q = 0; q < nt; q++) {
                    if (usedSlot[q]) continue;
                    int c, n, j; rkSlot(x, q, &c, &n, &j);
                    if (j ? t->j : (!t->j && t->c == c && t->n == n)) { hit = q; break; }
                }
                if (hit < 0) break;
                usedSlot[hit] = 1;
                curMem[cnt] = bMem[e];
                curSlot[cnt] = hit;
                cnt++;
            }
            if (cnt > bestCnt) {
                bestCnt = cnt;
                for (int u = 0; u < cnt; u++) { bestMem[u] = curMem[u]; bestSlot[u] = curSlot[u]; }
            }
        }
    }
    if (bestCnt < 2) return 0;
    for (int u = 0; u < bestCnt; u++) {
        pool[bestMem[u]].used = 1;
        gotOut[u] = bestMem[u];
        slotDone[bestSlot[u]] = 1;
    }
    return bestCnt;
}

static int rkResolvePicks(const RKResult *r, RKPickTile *pool, int nPool,
                          int *idx, int idxCap, int *off, int *len, int setCap) {
    int ns = 0, k = 0;
    static int blk[RK_ID_CAP_MATCH];
    int nb = nPool <= RK_ID_CAP_MATCH ? rkBlockIds(pool, nPool, blk) : 0;
    // Pass 1 first for every set, so no later set can take a tile out of a block
    // that the solver keeps as it is.
    static int claimN[RK_MAX_SETS], claim[RK_MAX_SETS][NNUM];
    for (int s = 0; s < r->nSets && s < RK_MAX_SETS; s++) {
        const RKSet *x = &r->sets[s];
        const int nt = x->n < NNUM ? x->n : NNUM;
        claimN[s] = nb ? rkClaimBlock(x, nt, pool, nPool, blk, nb, claim[s]) : 0;
    }
    // Pass 1.5: claim maximal contiguous on-board sub-runs / partial group blocks (>= 2 tiles)
    // across all remaining sets before single-tile greedy matching.
    static int partN[RK_MAX_SETS], partQ[RK_MAX_SETS], partSlots[RK_MAX_SETS][NNUM];
    static unsigned char partDone[RK_MAX_SETS][NNUM];
    for (int s = 0; s < r->nSets && s < RK_MAX_SETS; s++) {
        partN[s] = 0; partQ[s] = 0;
        memset(partDone[s], 0, sizeof partDone[s]);
        if (claimN[s]) continue;
        const RKSet *x = &r->sets[s];
        const int nt = x->n < NNUM ? x->n : NNUM;
        for (int q = 0; q < nt; q++) partSlots[s][q] = -1;
        if (x->kind == RK_SET_RUN) {
            partN[s] = rkClaimPartialRun(x, nt, pool, nPool, partSlots[s], &partQ[s]);
        } else if (nb) {
            partN[s] = rkClaimPartialGroup(x, nt, pool, nPool, blk, nb, partSlots[s], partDone[s]);
        }
    }
    for (int s = 0; s < r->nSets && s < RK_MAX_SETS; s++) {
        const RKSet *x = &r->sets[s];
        const int nt = x->n < NNUM ? x->n : NNUM;
        const int run = x->kind == RK_SET_RUN;
        int got[NNUM], m = 0, prev = -1;
        if (claimN[s]) {
            for (int q = 0; q < claimN[s]; q++) got[m++] = claim[s][q];
        } else if (run && partN[s] > 0) {
            int q0 = partQ[s], q1 = q0 + partN[s] - 1;
            int base = -1;
            for (int q = 0; q < nt; q++) if (!x->t[q].joker) { base = x->t[q].num - q; break; }
            // Fill right of claimed sub-run (chaining +1)
            prev = partSlots[s][q1];
            for (int q = q1 + 1; q < nt; q++) {
                const RKTile *t = &x->t[q];
                int i = t->joker ? rkPickAdjacent(pool, nPool, 0, 0, 1, prev, 1)
                                 : rkPickAdjacent(pool, nPool, x->color & 3, base < 0 ? t->num : base + q, 0, prev, 1);
                partSlots[s][q] = i;
                if (i >= 0) prev = i;
            }
            // Fill left of claimed sub-run (chaining -1)
            prev = partSlots[s][q0];
            for (int q = q0 - 1; q >= 0; q--) {
                const RKTile *t = &x->t[q];
                int i = t->joker ? rkPickAdjacent(pool, nPool, 0, 0, 1, prev, -1)
                                 : rkPickAdjacent(pool, nPool, x->color & 3, base < 0 ? t->num : base + q, 0, prev, -1);
                partSlots[s][q] = i;
                if (i >= 0) prev = i;
            }
            for (int q = 0; q < nt; q++) if (partSlots[s][q] >= 0) got[m++] = partSlots[s][q];
        } else if (!run && partN[s] > 0) {
            for (int u = 0; u < partN[s]; u++) { got[m++] = partSlots[s][u]; prev = partSlots[s][u]; }
            for (int q = 0; q < nt; q++) {
                if (partDone[s][q]) continue;
                const RKTile *t = &x->t[q];
                int i = t->joker ? rkPickNear(pool, nPool, 0, 0, 1, prev)
                                 : rkPickNear(pool, nPool, t->color & 3, x->num, 0, prev);
                if (i >= 0) { got[m++] = i; prev = i; }
            }
        } else {
            int base = -1;
            if (run)
                for (int q = 0; q < nt; q++) if (!x->t[q].joker) { base = x->t[q].num - q; break; }
            for (int q = 0; q < nt; q++) {
                const RKTile *t = &x->t[q];
                int i;
                if (t->joker)  i = rkPickNear(pool, nPool, 0, 0, 1, prev);
                else if (run)  i = rkPickNear(pool, nPool, x->color & 3, base < 0 ? t->num : base + q, 0, prev);
                else           i = rkPickNear(pool, nPool, t->color & 3, x->num, 0, prev);
                if (i >= 0) { got[m++] = i; prev = i; }
            }
        }
        if (m >= 3 && ns < setCap && k + m <= idxCap) {
            off[ns] = k; len[ns] = m;
            for (int q = 0; q < m; q++) idx[k++] = got[q];
            ns++;
        }
    }
    return ns;
}
// RK_MATCH_CORE_END

// Grow-only scratch arrays for the bridge (main thread only, never shrunk).
static void *rkScratch(void **buf, int *cap, int n, size_t elem) {
    if (n <= *cap) return *buf;
    void *p = realloc(*buf, (size_t)n * elem);
    if (!p) return NULL;
    *buf = p; *cap = n;
    return p;
}

// The one solver result the overlay and AUTO read. Filled and consumed within a
// single main-thread call (refresh / autoTap); nothing keeps a pointer into it past
// that call, so the next solve may overwrite it.
static RKResult gBridgeRes;

typedef enum { RK_SOLVE_NOTILES, RK_SOLVE_INFEASIBLE, RK_SOLVE_OK, RK_SOLVE_BADREAD } RKSolveStatus;
static NSString * const kRKBadReadMsg = @"타일 값을 못 읽음 — 오프셋 불일치 (게임 업데이트?)";

// One pass over the gathered tiles into a pick array (*outRec, *outN; owned here and
// valid until the next call), then one rk_solve_ex into *res. grid: also read the
// board tiles' gx/gy (the set matcher needs them; the rack overlay does not).
// RK_SOLVE_INFEASIBLE leaves res empty (placed -1, no sets, nothing to place).
// RK_SOLVE_BADREAD: the tiles fail rkTilesPlausible (values read at offsets that do
// not match this build); nothing is solved and res is left empty.
// allJokers: every rack joker must be placed (rkSolveTilesEx), for a go-out check.
static RKSolveStatus rkSolveGatheredEx(NSArray<NSDictionary*> *tiles, BOOL grid, BOOL allJokers,
                                       RKResult *res, RKPickTile **outRec, int *outN) {
    static void *sBuf = NULL; static int sCap = 0;
    *outRec = NULL; *outN = 0;
    if (!tiles.count) return RK_SOLVE_NOTILES;
    RKPickTile *rec = (RKPickTile *)rkScratch(&sBuf, &sCap, (int)MIN(tiles.count, (NSUInteger)INT_MAX),
                                              sizeof(RKPickTile));
    int n = 0, otherJokers = 0;
    if (rec) {
        int i = 0;
        for (NSDictionary *t in tiles) {
            const int loc = [t[@"loc"] intValue];
            if (loc == 2 || (loc == 1 && [t[@"mine"] boolValue])) {
                RKPickTile *p = &rec[n++];
                p->c = [t[@"c"] intValue]; p->n = [t[@"n"] intValue]; p->j = [t[@"j"] boolValue] ? 1 : 0;
                p->loc = loc; p->used = 0; p->src = i;
                p->gx = (grid && loc == 2) ? [t[@"gx"] intValue] : 0;
                p->gy = (grid && loc == 2) ? [t[@"gy"] intValue] : 0;
            } else if ([t[@"j"] boolValue]) {
                otherJokers++;
            }
            if (++i >= sCap) break;
        }
    }
    *outRec = rec; *outN = n;
    if (!rkTilesPlausible(rec, n, otherJokers)) { rkResEmpty(res); return RK_SOLVE_BADREAD; }
    int solved = grid ? rkSolveTilesMinDiff(rec, n, allJokers ? 1 : 0, res)
                      : rkSolveTilesEx(rec, n, allJokers ? 1 : 0, res);
    return solved < 0 ? RK_SOLVE_INFEASIBLE : RK_SOLVE_OK;
}

static RKSolveStatus rkSolveGathered(NSArray<NSDictionary*> *tiles, BOOL grid, RKResult *res,
                                     RKPickTile **outRec, int *outN) {
    return rkSolveGatheredEx(tiles, grid, NO, res, outRec, outN);
}

// ================= Tile gather (screen coords via Unity camera) =================
// Returns an array of dicts: {color,num,joker,loc,owner,x,y} with x,y in UIKit
// points. Must run on the Unity/main thread.
// Resolve il2cpp + locate the images we need, on demand (safe on the main thread
// once the game is running). Removes any dependency on the capture thread.
static BOOL resolveOffsets(void);  // defined below
static BOOL ensureImages(void) {
    if (gAsmImg && gCoreImg) {
        // A first resolve can fail while classes are still coming up; retry it
        // (returns at once when already resolved).
        if (!OFF.resolved) resolveOffsets();
        return YES;
    }
    tryGrabUnityHandle();
    if (!resolveAPI()) return NO;
    void *dom = f_domain_get(); if (!dom) return NO;
    if (f_thread_attach) f_thread_attach(dom);
    size_t n = 0; void **as = f_domain_get_assemblies(dom, &n);
    for (size_t a = 0; a < n; a++) {
        const void *im = f_assembly_get_image(as[a]);
        const char *nm = (im && f_image_get_name) ? f_image_get_name(im) : NULL;
        if (!nm) continue;
        if (!gAsmImg  && strcmp(nm, "Assembly-CSharp.dll") == 0) gAsmImg = im;
        if (!gCoreImg && strcmp(nm, "UnityEngine.CoreModule.dll") == 0) gCoreImg = im;
    }
    if (!(gAsmImg && gCoreImg)) return NO;
    resolveOffsets();
    return YES;
}

typedef struct { const char *name; size_t *dst; } RKFieldSpec;

// Writes the offset of each listed instance field of cls (the list ends at a NULL
// name, at most 32 entries) and returns how many distinct entries were found.
static int rkResolveFields(void *cls, const RKFieldSpec *fs) {
    if (!cls || !f_class_get_fields || !f_field_get_name || !f_field_get_offset) return 0;
    unsigned got = 0; int found = 0;
    void *iter = NULL, *field;
    while ((field = f_class_get_fields(cls, &iter))) {
        const char *fn = f_field_get_name(field);
        if (!fn) continue;
        int flags = f_field_get_flags ? f_field_get_flags(field) : 0;
        if (flags & 0x10) continue;                       // FIELD_ATTRIBUTE_STATIC
        for (int j = 0; j < 32 && fs[j].name; j++) {
            if (strcmp(fn, fs[j].name) != 0) continue;
            *fs[j].dst = f_field_get_offset(field);
            if (!(got & (1u << j))) { got |= 1u << j; found++; }
            break;
        }
    }
    return found;
}

// Take Color/NumericValue/IsJoker from cls, committing to OFF only when all three
// are there. how: see OFF.cvHow. For an embedded struct il2cpp reports boxed-object
// offsets, which include the 0x10 header, so anything smaller cannot be right.
static BOOL rkCardValueFrom(void *cls, char how) {
    if (!cls) return NO;
    size_t c = 0, n = 0, j = 0;
    const RKFieldSpec fs[] = { {"Color", &c}, {"NumericValue", &n}, {"IsJoker", &j}, {NULL, NULL} };
    if (rkResolveFields(cls, fs) != 3) return NO;
    bool emb = OFF.cvEmbedded;
    if (!OFF.cvKindKnown && how != 'd' && f_class_is_valuetype) emb = f_class_is_valuetype(cls);
    if (emb && (c < 0x10 || n < 0x10 || j < 0x10)) return NO;
    OFF.cv_Color = c; OFF.cv_NumericValue = n; OFF.cv_IsJoker = j;
    OFF.cvEmbedded = emb; OFF.cvHow = how; OFF.cvResolved = true;
    return YES;
}

// Card.CardValue is nested in Card, and il2cpp_class_from_name only indexes
// top-level types, so a by-name lookup alone returns NULL. Tried in order:
// (a) by name, in case a build un-nests it; (b) among Card's nested types;
// (c) the class of Card.Value's declared type. (d), the class of a live
// Card.Value object, is rkGatherTiles' job. Without the symbols to tell, Value
// is taken to be a reference (the historically verified layout).
static void rkResolveCardValue(void *cardCls) {
    if (OFF.cvResolved) return;
    void *vType = NULL;
    if (cardCls && f_class_get_fields && f_field_get_name && f_field_get_type) {
        void *iter = NULL, *field;
        while ((field = f_class_get_fields(cardCls, &iter))) {
            const char *fn = f_field_get_name(field);
            int flags = f_field_get_flags ? f_field_get_flags(field) : 0;
            if (fn && !(flags & 0x10) && strcmp(fn, "Value") == 0) { vType = f_field_get_type(field); break; }
        }
    }
    if (vType && f_type_get_type) {                       // IL2CPP_TYPE_VALUETYPE = 0x11
        OFF.cvEmbedded = f_type_get_type(vType) == 0x11;
        OFF.cvKindKnown = true;
    }
    if (gAsmImg && f_class_from_name &&
        rkCardValueFrom(f_class_from_name(gAsmImg, "", "CardValue"), 'a')) return;
    if (cardCls && f_class_get_nested_types && f_class_get_name) {
        void *iter = NULL, *nc;
        while ((nc = f_class_get_nested_types(cardCls, &iter))) {
            const char *nm = f_class_get_name(nc);
            if (nm && strcmp(nm, "CardValue") == 0 && rkCardValueFrom(nc, 'b')) return;
        }
    }
    if (vType && f_class_from_type) rkCardValueFrom(f_class_from_type(vType), 'c');
}

static BOOL resolveOffsets(void) {
    if (OFF.resolved) return YES;
    if (!gAsmImg || !f_class_from_name || !f_class_get_fields ||
        !f_field_get_name || !f_field_get_offset) return NO;

    // Top-level classes only (by name); Card.CardValue is nested, see rkResolveCardValue.
    struct { const char *cls; const char *ns; RKFieldSpec fields[12]; } specs[] = {
        { "Card", "", {
            {"OwnerPlayerID", &OFF.card_OwnerPlayerID}, {"CardID", &OFF.card_CardID},
            {"Location", &OFF.card_Location}, {"PositionX", &OFF.card_PositionX},
            {"PositionY", &OFF.card_PositionY}, {"MoveType", &OFF.card_MoveType},
            {"Value", &OFF.card_Value}, {NULL,NULL} }},
        { "TileContainer", "", {
            {"CardData", &OFF.tc_CardData}, {"CachedTransform", &OFF.tc_CachedTransform},
            {"CurrentTargetPosition", &OFF.tc_CurrentTargetPosition},
            {"IsFaceUp", &OFF.tc_IsFaceUp},
            {"CurrentPositionX", &OFF.tc_CurrentPositionX},
            {"CurrentPositionY", &OFF.tc_CurrentPositionY},
            {"CurrentLocation", &OFF.tc_CurrentLocation}, {NULL,NULL} }},
        { "RmkbGameView3D", "", {
            {"Tiles", &OFF.gv_Tiles},
            {"_boardGridWidth", &OFF.gv_boardGridWidth},
            {"_boardGridHeight", &OFF.gv_boardGridHeight},
            {"_boardGridXOffset", &OFF.gv_boardGridXOffset},
            {"_boardGridYOffset", &OFF.gv_boardGridYOffset}, {NULL,NULL} }},
        { "RmkbMovesData", "", {
            {"TargetLocation", &OFF.md_TargetLocation},
            {"TargetPositionX", &OFF.md_TargetPositionX},
            {"TargetPositionY", &OFF.md_TargetPositionY},
            {"PreferredCardToAttatchTo", &OFF.md_PreferredCardToAttatchTo},
            {"MovedCards", &OFF.md_MovedCards}, {NULL,NULL} }},
    };

    // Every listed field counts, found or not: a class that is missing (or not up
    // yet) leaves resolved false, and ensureImages retries on the next call.
    int total = 0, found = 0;
    void *cardCls = NULL;
    for (size_t s = 0; s < sizeof(specs) / sizeof(specs[0]); s++) {
        for (int j = 0; specs[s].fields[j].name; j++) total++;
        void *cls = f_class_from_name(gAsmImg, specs[s].ns, specs[s].cls);
        if (!cls) continue;
        if (strcmp(specs[s].cls, "Card") == 0) cardCls = cls;
        found += rkResolveFields(cls, specs[s].fields);
    }
    rkResolveCardValue(cardCls);
    OFF.resolved = (found == total);
    return OFF.resolved;
}

// Colour (0..3), 0-based number and joker flag of a Card's value; NO when the
// CardValue layout is unresolved or the card has no value object. Reference
// layout: Card.Value points to a CardValue object. Embedded: the struct sits
// inline at card + card_Value, and the cv_* offsets (which include the 0x10
// object header) are rebased onto it; there is no pointer to null-check.
static BOOL rkReadCardValue(void *card, int *color, int *num0, bool *joker) {
    if (!card || !OFF.cvResolved) return NO;
    const char *base;
    if (OFF.cvEmbedded) {
        base = (const char *)card + OFF.card_Value - 0x10;
    } else {
        base = *(const char * const *)((const char *)card + OFF.card_Value);
        if (!base) return NO;
    }
    *color = *(const int *)(base + OFF.cv_Color);
    *num0  = *(const int *)(base + OFF.cv_NumericValue);
    *joker = *(const unsigned char *)(base + OFF.cv_IsJoker) != 0;
    return YES;
}

// The capture hooks used to be installed only from the background recon thread,
// which blocks indefinitely inside il2cpp_domain_get() on some launches — in
// those runs no hook ever got installed (observed: log had no "hook ..." lines
// at all), so gGameData/gManip stayed null and auto-place had nothing to drive.
// Install them from the main thread instead, off the same proven path SOLVE uses.
static void ensureHooksMainThread(void) {
    static BOOL tried = NO;
    if (tried || !ensureImages()) return;
    tried = YES;
    rkBoot("images-resolved");
    installCaptureHook(gAsmImg);
    rkBoot("capture-hooks-done");
}

// ---- move application ----
// A move is: card IDs + destination. Build the same RmkbMovesData a real drag
// produces and hand it to the game's own validator, so legality, turn state and
// animation all stay the game's business.
// RmkbMovesData field offsets resolved at runtime (OFF.md_*).
// Enums: MoveType.PlayerAction=0; RmkbMoveDetails.MoveTiles=0; CardLocation Board=2.
// Build one move carrying a whole set. MovedCards is a List<int> precisely
// because a move is meant to relocate several tiles at once; issuing one move
// per tile makes every intermediate board state a broken set, which the game
// validates and refuses. Placing tiles one at a time only ever worked into empty
// space far from other tiles.
// Build the move exactly the way OnMouseUp does (decompiled):
//   md = new RmkbMovesData()            // ctor only
//   md.TargetLocation = 2               // OFF.md_TargetLocation
//   md.TargetPositionX/Y = cell         // OFF.md_TargetPositionX/Y
//   for each card: MovedCards.Add(id) and card.MoveType = 2   // OFF.card_MoveType
// It never touches TypeOfMove, MoveMakingSeat, MoveDetails or
// PreferredCardToAttatchTo — earlier builds filled those in by guesswork, and the
// per-card MoveType write was missing entirely, which is the step the game does
// before firing the event.
// Opt-in diagnostics: writes only when a file named rk_capture sits next to the
// log, so normal play stays silent and a noisy build cannot spoil a game.
// rkLogOn() is the same decision RKLOG makes, exposed so a caller can skip
// building a diagnostic string nobody will write. Decided once per process.
static NSString *gLogPath = nil;
static NSString *gLastExec = nil;   // the last auto move, printed only if refused
static BOOL rkLogOn(void) {
    static int on = -1;
    if (on < 0) {
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
        on = [[NSFileManager defaultManager] fileExistsAtPath:
              [dir stringByAppendingPathComponent:@"rk_capture"]] ? 1 : 0;
        gLogPath = [dir stringByAppendingPathComponent:@"rk_recon.log"];
    }
    return on != 0;
}
static void RKLOG(NSString *fmt, ...) NS_FORMAT_FUNCTION(1,2);
static void RKLOG(NSString *fmt, ...) {
    if (!rkLogOn()) return;
    NSString *path = gLogPath;
    va_list ap; va_start(ap, fmt);
    NSString *line = [[[NSString alloc] initWithFormat:fmt arguments:ap]
                      stringByAppendingString:@"\n"];
    va_end(ap);
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) { [line writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil]; return; }
    @try { [fh seekToEndOfFile]; [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; }
    @finally { [fh closeFile]; }
}

static BOOL rkApplyMove(void *md);      // defined below

// Tiles are given as parallel arrays (card id, Card*), in the order the game
// should receive them. The Card* is the one captured when the plan was built.
static void *rkBuildMove(const int *ids, void *const *cards, int count,
                         int targetX, int targetY, int attachTo) {
    if (!ids || !cards || count <= 0) return NULL;
    if (!OFF.resolved) return NULL;
    if (!f_object_new || !f_object_get_class || !f_class_from_name ||
        !f_class_get_method_from_name || !f_runtime_invoke) return NULL;
    // Class and method pointers live as long as the process; cache them once
    // resolved (never a NULL, so a too-early call simply retries next time).
    static void *sCls = NULL, *sCtor = NULL, *sListCls = NULL, *sAdd = NULL;
    if (!sCls) {
        void *cls = f_class_from_name(gAsmImg, "", "RmkbMovesData");
        if (!cls) { return NULL; }
        sCls = cls;
    }
    if (!sCtor) sCtor = f_class_get_method_from_name(sCls, ".ctor", 0);
    void *md = f_object_new(sCls);
    if (!md) { return NULL; }
    if (sCtor) { void *exc = NULL; f_runtime_invoke(sCtor, md, NULL, &exc);
                 if (exc) { return NULL; } }
    void *lst = *(void**)((char*)md + OFF.md_MovedCards);
    if (!lst) { return NULL; }
    void *lcls = f_object_get_class(lst);
    if (!lcls) { return NULL; }
    if (lcls != sListCls || !sAdd) {
        void *mAdd = f_class_get_method_from_name(lcls, "Add", 1);
        if (!mAdd) { return NULL; }
        sListCls = lcls; sAdd = mAdd;
    }
    for (int k = 0; k < count; k++) {
        int idv = ids[k];
        void *args[1] = { &idv }; void *exc = NULL;
        f_runtime_invoke(sAdd, lst, args, &exc);
        if (exc) { return NULL; }
        void *card = cards[k];
        if (card) *(int*)((char*)card + OFF.card_MoveType) = 2;
    }
    *(int*)((char*)md + OFF.md_TargetLocation) = 2;
    *(int*)((char*)md + OFF.md_TargetPositionX) = targetX;
    *(int*)((char*)md + OFF.md_TargetPositionY) = targetY;
    // PreferredCardToAttatchTo is -1 for "none" — captured from real drags, which
    // always carry -1 (typ=0 seat=0 det=0 loc=2 x=.. y=.. attach=-1 cards=[id]).
    // Card ids start at 0, so the old "leave it at 0 / pass the anchor id" both
    // named a real card to attach to and sent the tile somewhere else; that, not
    // board legality, is why every board->board move came back refused.
    (void)attachTo;
    *(int*)((char*)md + OFF.md_PreferredCardToAttatchTo) = -1;
    return md;
}

// Apply through the view's move event — the same entry point OnMouseUp uses at
// the end of a real drag — so validation, turn state and the on-screen refresh
// all run. Calling ValidateAndApplyMove directly (first attempt) returned without
// an exception but nothing moved on screen: it only mutates game data, and the
// redraw lives further up the pipeline.
// Apply a move, then repaint. FireMoveMadeEvent alone never landed a tile — it is
// only a notification. ValidateAndApplyMove is what mutates the game data (an
// early test returned a validation state with no exception, which was misread as
// a failure because nothing moved on screen), and PrepareTileObjects rebuilds the
// tiles from that data. Note these are *calls*; hooking either one crashed the
// game, calling them never has.
static void *rkFindObject(const void *img, const char *ns, const char *name);  // defined below
// Apply via the view's move event. This is the path a real drag ends on, and it
// is the only one observed to actually relocate tiles on screen. Driving
// ValidateAndApplyMove directly updated nothing visible and, with the commit flag
// on, still left the model untouched.
static BOOL rkApplyMove(void *md) {
    if (!md) return NO;
    if (!gView) gView = rkFindObject(gAsmImg, "", "RmkbGameView3D");
    if (!gView) { return NO; }
    static void *sFire = NULL;                   // cached once resolved, never NULL
    if (!sFire) {
        if (!f_class_from_name || !f_class_get_method_from_name) return NO;
        void *vcls = f_class_from_name(gAsmImg, "", "RmkbGameView3D");
        sFire = vcls ? f_class_get_method_from_name(vcls, "FireMoveMadeEvent", 1) : NULL;
    }
    void *mFire = sFire;
    if (!mFire || !f_runtime_invoke) { return NO; }
    void *args[1] = { md };
    void *exc = NULL;
    f_runtime_invoke(mFire, gView, args, &exc);
    return exc == NULL;
}

// Move the 3D tiles to match the board data. ValidateAndApplyMove updates the
// model (and the container's CurrentPosition), but nothing repositions the
// objects, so AUTO looked like it did nothing while the pending list drained.
//
// Self-calibrating on purpose: GetBoardWorldPosition's argument convention
// (absolute 100-based cell vs board-relative) is not documented anywhere we can
// see, so first check it against a tile that is already sitting still. Only if
// the computed world position matches that tile's actual transform do we move
// anything — a wrong convention would fling every tile to a bogus spot.
//
// Called at the start of every AUTO tick, after every fired move, on ticks that
// fire nothing, at the end of a run and twice shortly after it: the game can
// apply a move later than the invoke returns, so one call right after firing
// would leave that tile (and always the last one of a run) where it was.
static void rkSyncVisuals(void) {
    if (!gView || !ensureImages()) return;
    if (!OFF.resolved) return;
    if (!f_class_from_name || !f_class_get_method_from_name || !f_runtime_invoke) return;
    // Method pointers are stable for the process; resolve once, never cache NULL.
    static void *sWorld = NULL, *sGetPos = NULL, *sSetPos = NULL;
    if (!sWorld || !sGetPos || !sSetPos) {
        void *vcls = f_class_from_name(gAsmImg, "", "RmkbGameView3D");
        void *trC  = f_class_from_name(gCoreImg, "UnityEngine", "Transform");
        void *w = vcls ? f_class_get_method_from_name(vcls, "GetBoardWorldPosition", 2) : NULL;
        void *g = trC ? f_class_get_method_from_name(trC, "get_position", 0) : NULL;
        void *s = trC ? f_class_get_method_from_name(trC, "set_position", 1) : NULL;
        if (!w || !g || !s) { return; }
        sWorld = w; sGetPos = g; sSetPos = s;
    }
    void *mWorld = sWorld, *mGetPos = sGetPos, *mSetPos = sSetPos;

    // Board origin, from the view's own _boardGridXOffset/_boardGridYOffset (the
    // same pair rkBoardBounds reads). 100,100 is the observed default and only a
    // guard for a view that has not laid the board out yet.
    int bOrgX = *(int*)((char*)gView + OFF.gv_boardGridXOffset);
    int bOrgY = *(int*)((char*)gView + OFF.gv_boardGridYOffset);
    if (bOrgX <= 0 || bOrgY <= 0) { bOrgX = 100; bOrgY = 100; }
    void *arr = *(void**)((char*)gView + OFF.gv_Tiles);
    size_t cnt = (arr && f_array_length) ? f_array_length(arr) : 0;
    if (!cnt) { return; }
    void **elems = (void**)((char*)arr + 0x20);

    // The calibration pass already asked for (model position, actual position)
    // of every board tile it looked at up to the one that calibrated; the apply
    // pass would ask the same two questions again for those tiles. Nothing changes
    // in between — pass 0 moves nothing, GetBoardWorldPosition depends only on
    // the cell and the view, and each set_position in pass 1 moves only its own
    // tile's transform — so pass 1 reuses those answers instead of re-invoking.
    // Every tile still goes through the same comparison and the same writes.
    enum { kSyncMemo = 160 };
    struct { float w[3], p[3]; } memo[kSyncMemo];
    unsigned char memoOK[kSyncMemo];
    memset(memoOK, 0, sizeof(memoOK));

    // The view whose convention last checked out. See the end of pass 0.
    static void *sCalView = NULL;
    BOOL calibrated = NO;
    int moved = 0;
    for (size_t pass = 0; pass < 2; pass++) { // pass 0 = calibrate, 1 = apply
        for (size_t i = 0; i < cnt; i++) {
            void *tc = elems[i]; if (!tc) continue;
            void *transform = *(void**)((char*)tc + OFF.tc_CachedTransform); if (!transform) continue;
            void *card = *(void**)((char*)tc + OFF.tc_CardData); if (!card) continue;
            if (*(int*)((char*)card + OFF.card_Location) != 2) continue;
            void *exc = NULL;
            float w[3], p[3];
            if (pass == 1 && i < kSyncMemo && memoOK[i]) {
                memcpy(w, memo[i].w, sizeof(w)); memcpy(p, memo[i].p, sizeof(p));
            } else {
                // Board-origin-relative, measured: for cell(101,103) the tile sits at
                // world (-4.61,-0.14) and GetBoardWorldPosition(1,3) returns exactly
                // that, while passing the absolute cell returns (100.39,-160.14).
                float gx = (float)(*(int*)((char*)card + OFF.card_PositionX) - bOrgX);
                float gy = (float)(*(int*)((char*)card + OFF.card_PositionY) - bOrgY);
                void *wargs[2] = { &gx, &gy };
                void *wbox = f_runtime_invoke(mWorld, gView, wargs, &exc);
                if (exc || !wbox) continue;
                memcpy(w, (char*)wbox + 0x10, sizeof(w));
                void *pbox = f_runtime_invoke(mGetPos, transform, NULL, &exc);
                if (exc || !pbox) continue;
                memcpy(p, (char*)pbox + 0x10, sizeof(p));
                if (pass == 0 && i < kSyncMemo) {
                    memcpy(memo[i].w, w, sizeof(w)); memcpy(memo[i].p, p, sizeof(p));
                    memoOK[i] = 1;
                }
            }
            float d = fabsf(w[0]-p[0]) + fabsf(w[1]-p[1]) + fabsf(w[2]-p[2]);
            if (pass == 0) {
                if (d < 0.05f) { // this tile is already where the formula says
                    calibrated = YES;

                    break;
                }
                continue;
            }
            if (d < 0.01f) continue;                       // already in place
            float wpos[3] = { w[0], w[1], w[2] };
            void *sargs[1] = { wpos };
            f_runtime_invoke(mSetPos, transform, sargs, &exc);
            *(float*)((char*)tc + OFF.tc_CurrentTargetPosition) = w[0];
            *(float*)((char*)tc + OFF.tc_CurrentTargetPosition + 4) = w[1];
            if (OFF.tc_IsFaceUp - OFF.tc_CurrentTargetPosition >= 12)
                *(float*)((char*)tc + OFF.tc_CurrentTargetPosition + 8) = w[2];
            *(int*)((char*)tc + OFF.tc_CurrentPositionX) = *(int*)((char*)card + OFF.card_PositionX);
            *(int*)((char*)tc + OFF.tc_CurrentPositionY) = *(int*)((char*)card + OFF.card_PositionY);
            *(int*)((char*)tc + OFF.tc_CurrentLocation) = *(int*)((char*)card + OFF.card_Location);
            if (!exc) moved++;
        }
        // Calibration is remembered per view. The argument convention is a
        // property of the view, not of the moment: once one board tile of this
        // view has sat exactly where the formula puts it, the formula is right for
        // that view. The guard exists to catch a wrong convention, not to veto
        // individual calls — and it used to veto exactly the calls that matter,
        // when every board tile had just moved (first tiles onto an empty board,
        // or the only board tiles are the ones just placed), so nothing matched and
        // the sync was skipped although the same view calibrated a moment earlier.
        // A view that has never calibrated is still refused.
        if (pass == 0) {
            if (calibrated) sCalView = gView;
            else if (sCalView != gView) return;
        }
    }

}

// Find the first live instance of a UnityEngine.Object subclass, the same way the
// tile gather locates the view.
static void *rkFindObject(const void *img, const char *ns, const char *name) {
    if (!ensureImages() || !f_runtime_invoke || !f_class_get_type || !f_type_get_object) return NULL;
    if (!f_class_from_name || !f_class_get_method_from_name || !img || !ns || !name) return NULL;
    // Cached once resolved (never NULL). The class is cached for the last
    // (image, namespace, name) asked for; the only caller asks for one class.
    static void *sFind = NULL;
    static void *sCls = NULL; static const void *sImg = NULL;
    static char sNs[64], sName[64];
    if (!sFind) {
        void *objC = f_class_from_name(gCoreImg, "UnityEngine", "Object");
        sFind = objC ? f_class_get_method_from_name(objC, "FindObjectsOfTypeAll", 1) : NULL;
    }
    void *cls = NULL;
    if (sCls && sImg == img && strcmp(sNs, ns) == 0 && strcmp(sName, name) == 0) {
        cls = sCls;
    } else {
        cls = f_class_from_name(img, ns, name);
        if (cls && strlen(ns) < sizeof(sNs) && strlen(name) < sizeof(sName)) {
            strcpy(sNs, ns); strcpy(sName, name); sImg = img; sCls = cls;
        }
    }
    void *mFind = sFind;
    if (!mFind || !cls) return NULL;
    void *pv[1] = { f_type_get_object(f_class_get_type(cls)) };
    void *exc = NULL;
    void *arr = f_runtime_invoke(mFind, NULL, pv, &exc);
    if (exc || !arr) return NULL;
    size_t n = f_array_length ? f_array_length(arr) : 0;
    if (!n) return NULL;
    return *(void**)((char*)arr + 0x20);
}

// Board bounds. The capture hooks only fire on match entry / tile move, so a
// match already in progress leaves gGameData null — don't depend on it. Prefer
// the manipulator's own grid fields (0x60 _gridWidth, 0x64 _gridHeight,
// 0x68 _boardStartX, 0x6c _boardStartY), and fall back to the extents of the
// tiles we can already see.
// The playable rectangle, read straight off RmkbGameView3D. Field offsets
// resolved at runtime (OFF.gv_*).
//
// This replaces reading RmkbGameData, which only ever arrived through an inline
// hook on SetRackPositionsFromLocalData. The view is better on both counts: it is
// reachable with a plain runtime call (FindObjectsOfTypeAll), so nothing has to be
// code-patched — and it is populated even when joining a match already in progress,
// which used to leave gGameData null and make AUTO refuse to run.
//
// Verified on device: the view reported origin (100,100) size 12x4 while the board
// tiles sat at x=101..105, y=101..102 — the same 100-based space, and the 12x4 the
// board is known to start at.
//
// Do NOT use the manipulator's _grid instead — that is a 200x200 backing store, and
// trusting it put test tiles at x=115, off to the side of the real board. There is
// no tile-extent fallback either: stray tiles outside the play area dragged the
// inferred origin to x=99 and every queued target landed off-board, so the game
// refused the lot. Better to refuse to run than to aim at nothing.
static BOOL rkBoardBounds(NSArray *tiles, int *x0, int *w, int *y0, int *h) {
    (void)tiles;
    if (!gView || !OFF.resolved) return NO;
    int gw = *(int*)((char*)gView + OFF.gv_boardGridWidth);
    int gh = *(int*)((char*)gView + OFF.gv_boardGridHeight);
    int sx = *(int*)((char*)gView + OFF.gv_boardGridXOffset);
    int sy = *(int*)((char*)gView + OFF.gv_boardGridYOffset);
    if (gw <= 0 || gh <= 0 || gw >= 64 || gh >= 64) return NO;
    *x0 = sx; *w = gw; *y0 = sy; *h = gh;
    return YES;
}

// ================= AUTO tick core (pure C) =================
// Everything one AUTO tick decides, written against plain structs so it can run
// without the game (no ObjC, no il2cpp). The tick reads the live tiles into an
// RKLiveTile array, indexes them once (rkIndexLive), and rkAutoStep walks the
// set queue exactly as the original NSDictionary/NSSet version did:
//   posOf[id]       -> rkLiveById   (array indexed by card id; linear fallback)
//   occupied "x,y"  -> rkOccupied   (byte grid around the board; linear fallback)
//   rowPop[gy]      -> rowHas       (byte per board row)
// The fallbacks keep the answers exact for ids/cells outside the arrays, so the
// decisions do not depend on the array sizes.
// RK_AUTO_CORE_BEGIN
typedef struct { int id, loc, gx, gy; } RKLiveTile;

enum { RK_ID_CAP = 512, RK_GRID = 128, RK_GOFF = 16, RK_ROWCAP = 128 };

typedef struct {
    const RKLiveTile *t; int n;
    int bx, by, bw, bh;            // board rectangle, re-read every acting tick (the game grows it)
    int leftmost;                  // min gx of board tiles, or bx when there are none
    int byId[RK_ID_CAP];           // card id -> index into t, -1 if absent
    unsigned char occ[RK_GRID][RK_GRID];   // [y][x] relative to (bx-RK_GOFF, by-RK_GOFF)
    unsigned char rowHas[RK_ROWCAP];       // a board tile sits on row by+r
} RKLiveIndex;

// Every distinct move issued for a set: (moved tiles, target cell) and how often
// it went out / moved nothing. attach is left out on purpose — the payload always
// carries -1 (see rkBuildMove), so two moves differing only there are one gesture.
enum { RK_SIGMEM = 32 };           // >= the largest budget, 2*13+6 (a set has at most 13 tiles)
typedef struct { int start, len, tx, ty, issued, refused; } RKSigRec;

// Per-set state that persists across ticks (was the NSMutableDictionary `cur`).
// Lives in zero-filled NSMutableData, so every field starts at 0.
typedef struct {
    int defer;                     // "defer"
    int reseeded;                  // "reseeded"
    int hasAnchor, anchorId, anchorX;              // "anchorId" / "anchorX"
    int hasSig, sigTx, sigTy, sigAttach, sigStart, sigLen, sigN;   // "sig" / "sigN"
    int moves;                     // moves issued for this set (budget: rkSetBudget)
    int lastRefused;               // the tick reported the last issued move moved nothing
    int stallReloc;                // stall escalation 1 spent: relocated to a clean strip
    int wholeMoved;                // complete-but-dirty set already carried to a clean strip
    int nHist, lastHist;           // lastHist = slot+1 of the last issued move, 0 = none
    RKSigRec hist[RK_SIGMEM];
} RKSetState;

typedef struct { int off, n; RKSetState st; } RKPlanSet;   // ids[off .. off+n)

// What rkAutoStep did besides choosing a move, for the opt-in log.
enum { RK_EV_CAP = 16 };
enum {
    RK_EV_STALL_RELOCATE = 1,      // escalation 1: largest run carried to a clean strip
    RK_EV_DIRTY_RELOCATE,          // complete set touching a foreign tile, block carried away
    RK_EV_GIVEUP_STALL,            // escalation 2: same move refused/repeated again
    RK_EV_GIVEUP_BUDGET,           // more than rkSetBudget(n) moves
    RK_EV_GIVEUP_DIRTY,            // complete but still touching a foreign tile
    RK_EV_GIVEUP_NOSTRIP           // nowhere to put the set
};

typedef struct {
    const int *ids;                // card ids of every set, back to back
    RKPlanSet *sets;
    int *queue;                    // set indices; queue[0] is the set being worked
    int qcount;
    int nsets;                     // entries in sets
    int abandoned;                 // sets popped without ending complete and clean
    int evN;                       // events of the last rkAutoStep call (may exceed RK_EV_CAP)
    int evSet[RK_EV_CAP], evKind[RK_EV_CAP];
    int growTried;                 // the move out now aims at the row just past the board
    int noGrow;                    // such a move was refused: the board will not grow this run
} RKPlan;

typedef struct {
    int set;                       // plan set index the move belongs to
    int start, len;                // moved tiles: ids[off+start .. off+start+len)
    int tx, ty, attach;
    int coreI, coreLen, coreRow, coreL, coreR, n;   // for the log line
    int rep;                       // how many times in a row this exact move was chosen
    int esc;                       // 0 normal, 1 stall relocation, 2 dirty whole-block relocation
    int moves, budget;             // moves issued for the set including this one, and its cap
} RKMove;

// The move fired last tick, as it stood before firing, so the next tick can tell
// whether the game did anything with it. n == 0: nothing waiting.
enum { RK_PEND_CAP = 16 };
typedef struct { int set, n; RKLiveTile was[RK_PEND_CAP]; } RKPending;

static const char *rkEventName(int kind) {
    switch (kind) {
        case RK_EV_STALL_RELOCATE: return "escalate: relocate run to clean strip";
        case RK_EV_DIRTY_RELOCATE: return "escalate: move complete block off its neighbour";
        case RK_EV_GIVEUP_STALL:   return "give up: stalled after relocation";
        case RK_EV_GIVEUP_BUDGET:  return "give up: move budget spent";
        case RK_EV_GIVEUP_DIRTY:   return "give up: complete but touching a foreign tile";
        case RK_EV_GIVEUP_NOSTRIP: return "give up: no free strip";
    }
    return "?";
}

// One pass over the live tiles fills every lookup the tick needs.
static void rkIndexLive(RKLiveIndex *L, const RKLiveTile *t, int n,
                        int bx, int by, int bw, int bh) {
    L->t = t; L->n = n > 0 ? n : 0;
    L->bx = bx; L->by = by; L->bw = bw; L->bh = bh;
    memset(L->byId, 0xff, sizeof(L->byId));                // all -1
    memset(L->occ, 0, sizeof(L->occ));
    memset(L->rowHas, 0, sizeof(L->rowHas));
    int leftmost = INT_MAX;
    for (int i = 0; i < L->n; i++) {
        const RKLiveTile *p = &t[i];
        if (p->id >= 0 && p->id < RK_ID_CAP) L->byId[p->id] = i;   // last one wins, as in posOf
        if (p->loc != 2) continue;
        if (p->gx < leftmost) leftmost = p->gx;
        long long rx = (long long)p->gx - bx + RK_GOFF, ry = (long long)p->gy - by + RK_GOFF;
        if (rx >= 0 && rx < RK_GRID && ry >= 0 && ry < RK_GRID) L->occ[ry][rx] = 1;
        long long dr = (long long)p->gy - by;
        if (dr >= 0 && dr < RK_ROWCAP) L->rowHas[dr] = 1;
    }
    L->leftmost = leftmost == INT_MAX ? bx : leftmost;
}

static const RKLiveTile *rkLiveById(const RKLiveIndex *L, int id) {
    if (id >= 0 && id < RK_ID_CAP) {
        int k = L->byId[id];
        return (k >= 0 && k < L->n) ? &L->t[k] : NULL;
    }
    for (int k = L->n - 1; k >= 0; k--) if (L->t[k].id == id) return &L->t[k];
    return NULL;
}

// Is there a board tile at exactly (x, y)?
static int rkOccupied(const RKLiveIndex *L, int x, int y) {
    long long rx = (long long)x - L->bx + RK_GOFF, ry = (long long)y - L->by + RK_GOFF;
    if (rx >= 0 && rx < RK_GRID && ry >= 0 && ry < RK_GRID) return L->occ[ry][rx];
    for (int k = 0; k < L->n; k++)
        if (L->t[k].loc == 2 && L->t[k].gx == x && L->t[k].gy == y) return 1;
    return 0;
}

static int rkRowHas(const RKLiveIndex *L, int r) {   // r = row offset from by, r >= 0
    if (r >= 0 && r < RK_ROWCAP) return L->rowHas[r];
    for (int k = 0; k < L->n; k++)
        if (L->t[k].loc == 2 && L->t[k].gy == L->by + r) return 1;
    return 0;
}

// How many of the set's tiles starting at index i already sit side by side
// (same location, same row, ascending cells).
static int rkRunFrom(const RKLiveIndex *L, const int *ids, int n, int i) {
    if (i < 0 || i >= n) return 0;
    const RKLiveTile *pi = rkLiveById(L, ids[i]);
    if (!pi) return 0;
    int loc = pi->loc, row = pi->gy, prev = pi->gx, len = 1;
    for (int j = i + 1; j < n; j++) {
        const RKLiveTile *pj = rkLiveById(L, ids[j]);
        if (!pj || pj->loc != loc) break;
        if (pj->gy != row || pj->gx != prev + 1) break;
        prev = pj->gx; len++;
    }
    return len;
}

// Same idea backwards: the run that ENDS at index i (1 for i <= 0).
static int rkRunEndingAt(const RKLiveIndex *L, const int *ids, int n, int i) {
    if (i >= n) return 0;   // never asked for; keeps ids[] in bounds
    int st = i;
    while (st > 0) {
        const RKLiveTile *pa = rkLiveById(L, ids[st - 1]);
        const RKLiveTile *pb = rkLiveById(L, ids[st]);
        if (!pa || !pb) break;
        if (pa->loc != pb->loc) break;
        if (pa->gy != pb->gy) break;
        if (pa->gx + 1 != pb->gx) break;
        st--;
    }
    return i - st + 1;
}

// A strip for a new set, inside the board first: an untouched row, else `need`+1
// free cells with a blank on the left, else 2. Only then (grow = 1) the row just
// past the board — the game grows the board to meet a tile dropped there, but only
// up to its own maximum height, and refuses anything further (measured: a board
// at rows 100..106 refused every drop on row 107, so the run then stops growing,
// see RKPlan.noGrow).
// clean = 1 asks for clean strips only: the untouched row, or `need` cells free
// with a blank or the board edge on both sides (the strip must fit inside the
// board, so the cell after it is a real blank or the edge). The cramped last pass
// is skipped — it can start a set right against the next block. Relocations use
// clean strips; seeding keeps the last resort.
static int rkFreeStrip(const RKLiveIndex *L, int need, int clean, int grow, int *ox, int *oy) {
    int bx = L->bx, by = L->by, bw = L->bw, bh = L->bh;
    for (int r = 0; r < bh; r++)
        if (!rkRowHas(L, r)) {
            int x = L->leftmost;
            if (x < bx || x + need > bx + bw) x = bx;
            *ox = x; *oy = by + r;
            return 1;
        }
    for (int pass = 0; pass < (clean ? 1 : 2); pass++) {
        int want = pass == 0 ? need : 1;
        for (int r = 0; r < bh; r++)
            for (int c = 0; c < bw; c++) {
                if ((clean || pass == 0) && c + need > bw) continue;
                if (rkOccupied(L, bx + c - 1, by + r)) continue;
                int room = 1;
                for (int q = 0; q <= want && room; q++)
                    if (rkOccupied(L, bx + c + q, by + r)) room = 0;
                if (!room) continue;
                *ox = bx + c; *oy = by + r; return 1;
            }
    }
    if (grow && !rkRowHas(L, bh)) {
        int x = L->leftmost;
        if (x < bx || x + need > bx + bw) x = bx;
        *ox = x; *oy = by + bh;
        return 1;
    }
    return 0;
}

static void rkQueuePop(RKPlan *P) {
    if (P->qcount <= 0) return;
    memmove(P->queue, P->queue + 1, sizeof(int) * (size_t)(P->qcount - 1));
    P->qcount--;
}
static void rkQueueRotate(RKPlan *P) {             // front to back
    if (P->qcount <= 1) return;
    int f = P->queue[0];
    memmove(P->queue, P->queue + 1, sizeof(int) * (size_t)(P->qcount - 1));
    P->queue[P->qcount - 1] = f;
}

static void rkEvent(RKPlan *P, int set, int kind) {
    if (P->evN < RK_EV_CAP) { P->evSet[P->evN] = set; P->evKind[P->evN] = kind; }
    P->evN++;              // keeps counting past the cap; only the itemised list is cut
}

// Stop working on the front set: it is popped and counted as abandoned (the toast
// reports it), and the tick counts it as idle like any set it could not act on.
static void rkGiveUp(RKPlan *P, int si, int kind, int *idle) {
    P->abandoned++;
    rkEvent(P, si, kind);
    rkQueuePop(P); (*idle)++;
}

// A set gets 2n+6 moves: one per tile to bring it together, one per tile again
// for the game shoving things about, and a few relocations. Past that it is not
// converging and the rest of the plan should get the time.
static int rkSetBudget(int n) { return 2 * n + 6; }

static int rkHistFind(const RKSetState *st, int start, int len, int tx, int ty) {
    for (int k = 0; k < st->nHist && k < RK_SIGMEM; k++) {
        const RKSigRec *h = &st->hist[k];
        if (h->start == start && h->len == len && h->tx == tx && h->ty == ty) return k;
    }
    return -1;
}

// A move that has moved nothing at least once and has already gone out twice is
// never issued again — this is what caps any refused move at two attempts.
static int rkHistBlocked(const RKSetState *st, int start, int len, int tx, int ty) {
    int k = rkHistFind(st, start, len, tx, ty);
    return k >= 0 && st->hist[k].refused >= 1 && st->hist[k].issued >= 2;
}

// The tick's verdict on the move it fired for `set`: refused = none of the moved
// tiles changed location or cell (the game refused it or applied it as a no-op).
static void rkAutoFeedback(RKPlan *P, int set, int refused) {
    if (!P || set < 0 || set >= P->nsets) return;
    RKSetState *st = &P->sets[set].st;
    st->lastRefused = refused ? 1 : 0;
    if (refused && P->growTried) P->noGrow = 1;      // the board is at its full height
    P->growTried = 0;
    if (refused && st->lastHist > 0 && st->lastHist <= st->nHist && st->lastHist <= RK_SIGMEM)
        st->hist[st->lastHist - 1].refused++;
}

// Record where the tiles of *mv are right before it is fired.
static void rkPendRecord(RKPending *pd, const RKLiveIndex *L, const RKPlan *P, const RKMove *mv) {
    pd->set = mv->set; pd->n = 0;
    if (mv->set < 0 || mv->set >= P->nsets) return;
    const int *ids = P->ids + P->sets[mv->set].off + mv->start;
    for (int k = 0; k < mv->len && pd->n < RK_PEND_CAP; k++) {
        const RKLiveTile *p = rkLiveById(L, ids[k]);
        RKLiveTile w = { ids[k], -1, INT_MIN, INT_MIN };   // not readable before: "absent"
        pd->was[pd->n++] = p ? *p : w;
    }
}

// 1 = at least one recorded tile now has a different loc/gx/gy (or appeared /
// vanished), 0 = none moved, -1 = nothing pending.
static int rkPendVerify(const RKPending *pd, const RKLiveIndex *L) {
    if (pd->n <= 0) return -1;
    for (int k = 0; k < pd->n && k < RK_PEND_CAP; k++) {
        const RKLiveTile *w = &pd->was[k];
        const RKLiveTile *p = rkLiveById(L, w->id);
        if (!p) { if (w->loc != -1) return 1; continue; }
        if (w->loc == -1 || p->loc != w->loc || p->gx != w->gx || p->gy != w->gy) return 1;
    }
    return 0;
}

// Are cells [tx .. tx+len-1] on row ty free of foreign board tiles (tiles not in movedIds)?
static int rkCellsClearFor(const RKLiveIndex *L, const int *movedIds, int len, int tx, int ty) {
    for (int k = 0; k < len; k++) {
        int x = tx + k;
        if (!rkOccupied(L, x, ty)) continue;
        int self = 0;
        for (int m = 0; m < len; m++) {
            const RKLiveTile *p = rkLiveById(L, movedIds[m]);
            if (p && p->loc == 2 && p->gx == x && p->gy == ty) { self = 1; break; }
        }
        if (!self) return 0;
    }
    return 1;
}

// The set's largest run already side by side (board or rack), aimed at a free
// strip, leaving exact room in front of it for the tiles that go before it.
static int rkSeedMove(const RKLiveIndex *L, const int *ids, int n, int clean, int grow,
                      int *start, int *len, int *tx, int *ty) {
    int bestI = 0, bestL = 0;
    for (int i = 0; i < n; i++) {
        int Ln = rkRunFrom(L, ids, n, i);
        if (Ln > bestL) { bestL = Ln; bestI = i; }
    }
    if (bestL < 1) { bestL = 1; bestI = 0; }
    int fx, fy;
    if (!rkFreeStrip(L, n, clean, grow, &fx, &fy)) return 0;
    int tx0 = fx + bestI;
    if (tx0 + bestL > L->bx + L->bw) tx0 = L->bx + L->bw - bestL;
    if (tx0 < L->bx) tx0 = L->bx;
    *start = bestI; *len = bestL;
    *tx = tx0; *ty = fy;
    return 1;
}

// Same (tx, ty, attach, moved ids) as this set's last move?
static int rkSameAsLast(const RKSetState *st, const int *ids,
                        int start, int len, int tx, int ty, int attach) {
    int same = st->hasSig && st->sigTx == tx && st->sigTy == ty &&
               st->sigAttach == attach && st->sigLen == len;
    for (int k = 0; same && k < len; k++)
        if (ids[st->sigStart + k] != ids[start + k]) same = 0;
    return same;
}

// Work the queue for one acting tick: settle as many sets as need no move, and
// stop at the first move (returns 1, *mv filled, the set stays at the front) or
// when the queue empties / 32 spins pass (returns 0). Updates *idle and the
// per-set state; P->evN/evSet/evKind list what else happened, for the log.
//
// Termination. Every pass of the loop pops a set, rotates it (only while its
// defer <= qcount, so finitely often), or returns a move. A set never gets more
// than rkSetBudget(n) moves, so a run issues at most the sum of the budgets.
// A move that is chosen again right after the tick reported it refused, or for
// the third time in a row, or that was refused before and has gone out twice
// (rkHistBlocked), is not issued: the first time that happens the set's largest
// run is carried to a clean strip instead, the second time the set is given up.
// So no refused move goes out more than twice for a set.
static int rkAutoStep(const RKLiveIndex *L, RKPlan *P, int *idle, RKMove *mv) {
    int spins = 0;
    P->evN = 0;
    while (P->qcount > 0 && spins++ < 32) {
        int si = P->queue[0];
        RKPlanSet *ps = &P->sets[si];
        RKSetState *st = &ps->st;
        const int *ids = P->ids + ps->off;
        int n = ps->n;
        if (n <= 0) { rkQueuePop(P); (*idle)++; continue; }   // never planned (sets have >= 3)

        // Anchor on the longest run of the set already consecutive on the board.
        int coreI = -1, coreLen = 0, coreRow = 0, coreL = 0;
        for (int i = 0; i < n; i++) {
            const RKLiveTile *pi = rkLiveById(L, ids[i]);
            if (!pi || pi->loc != 2) continue;
            int row = pi->gy, x0 = pi->gx, len = 1, prev = x0;
            for (int j = i + 1; j < n; j++) {
                const RKLiveTile *pj = rkLiveById(L, ids[j]);
                if (!pj || pj->loc != 2) break;
                if (pj->gy != row || pj->gx != prev + 1) break;
                prev = pj->gx; len++;
            }
            if (len > coreLen) { coreLen = len; coreI = i; coreRow = row; coreL = x0; }
        }
        int coreR = coreL + coreLen - 1;

        int start = 0, len = 0, tx = INT_MIN, ty = 0, attach = -1, esc = 0;
        if (coreLen == n) {                       // whole set together — just check its ends
            int clean = !rkOccupied(L, coreL - 1, coreRow) && !rkOccupied(L, coreR + 1, coreRow);
            if (clean) { rkQueuePop(P); *idle = 0; continue; }
            int d = st->defer;
            if (d <= P->qcount) { st->defer = d + 1; rkQueueRotate(P); continue; }
            // Defers used up and still glued to a foreign tile: the board reads it
            // as one bigger block, usually invalid. Its tiles are side by side, so
            // carrying the whole block is a gesture a player can make — once, to a
            // clean strip. No clean strip, or dirty again afterwards: give up.
            int fx, fy;
            if (st->wholeMoved || !rkFreeStrip(L, n, 1, !P->noGrow, &fx, &fy)) {
                rkGiveUp(P, si, RK_EV_GIVEUP_DIRTY, idle); continue;
            }
            st->wholeMoved = 1;
            start = 0; len = n; tx = fx; ty = fy; attach = -1; esc = 2;
        } else if (coreLen == 0) {
            int fx, fy;
            if (!rkFreeStrip(L, n, 0, !P->noGrow, &fx, &fy)) { rkGiveUp(P, si, RK_EV_GIVEUP_NOSTRIP, idle); continue; }
            start = 0; len = n; tx = fx; ty = fy; attach = -1;
        } else {
            // Anchor watch: compared against this set's anchor from its last pass.
            int hasA = coreLen != 0;
            int aId = hasA ? ids[coreI] : 0, aNow = hasA ? coreL : INT_MIN;
            int anchorSlid = 0;
            if (hasA && st->hasAnchor && st->anchorId == aId) anchorSlid = (st->anchorX != aNow);
            if (hasA) { st->hasAnchor = 1; st->anchorId = aId; st->anchorX = aNow; }
            int loneInCrowd = (coreLen == 1 && anchorSlid && !st->reseeded);

            if (coreLen >= 1 && !loneInCrowd) {
                int m = coreI + coreLen;
                int hasR = (m < n), rStart = 0, rLen = 0, rTx = 0, rOkB = 0, rClear = 0;
                if (hasR) {
                    rLen = rkRunFrom(L, ids, n, m); if (rLen < 1) rLen = 1;
                    rStart = m; rTx = coreR + 1;
                    rOkB = (rTx >= L->bx && rTx + rLen <= L->bx + L->bw);
                    rClear = rOkB && rkCellsClearFor(L, ids + rStart, rLen, rTx, coreRow);
                }
                int hasL = (coreI > 0), lStart = 0, lLen = 0, lTx = 0, lOkB = 0, lClear = 0;
                if (hasL) {
                    lLen = rkRunEndingAt(L, ids, n, coreI - 1); if (lLen < 1) lLen = 1;
                    lStart = coreI - lLen; lTx = coreL - lLen;
                    lOkB = (lTx >= L->bx && lTx + lLen <= L->bx + L->bw);
                    lClear = lOkB && rkCellsClearFor(L, ids + lStart, lLen, lTx, coreRow);
                }
                if (rClear) {
                    start = rStart; len = rLen; tx = rTx; ty = coreRow; attach = ids[m - 1];
                } else if (lClear) {
                    start = lStart; len = lLen; tx = lTx; ty = coreRow; attach = ids[coreI];
                } else if (rOkB) {
                    start = rStart; len = rLen; tx = rTx; ty = coreRow; attach = ids[m - 1];
                } else if (lOkB) {
                    start = lStart; len = lLen; tx = lTx; ty = coreRow; attach = ids[coreI];
                } else if (!hasR && !hasL) {
                    rkGiveUp(P, si, RK_EV_GIVEUP_DIRTY, idle); continue;
                } else {
                    // Pinned against board edge(s): relocate to a clean strip instead of firing OOB.
                    if (!rkSeedMove(L, ids, n, 1, !P->noGrow, &start, &len, &tx, &ty) &&
                        !rkSeedMove(L, ids, n, 0, !P->noGrow, &start, &len, &tx, &ty)) {
                        rkGiveUp(P, si, RK_EV_GIVEUP_NOSTRIP, idle); continue;
                    }
                    attach = -1;
                    st->reseeded = 1;
                }
            } else {
                // Seed the set: the largest run it already has, moved somewhere stable.
                if (!rkSeedMove(L, ids, n, 0, !P->noGrow, &start, &len, &tx, &ty)) {
                    rkGiveUp(P, si, RK_EV_GIVEUP_NOSTRIP, idle); continue;
                }
                attach = -1;
                if (coreLen >= 1) st->reseeded = 1;      // one relocation per set
            }
        }

        // Budget: past 2n+6 moves the set is not converging.
        if (st->moves >= rkSetBudget(n)) { rkGiveUp(P, si, RK_EV_GIVEUP_BUDGET, idle); continue; }

        // Stall watch. Re-issuing a move the game just refused, or one chosen a
        // third time in a row although it did move tiles, changes nothing;
        // escalate instead.
        int same = rkSameAsLast(st, ids, start, len, tx, ty, attach);
        int rep = same ? st->sigN + 1 : 0;
        if ((same && (st->lastRefused || rep >= 2)) || rkHistBlocked(st, start, len, tx, ty)) {
            int s2 = 0, l2 = 0, x2 = 0, y2 = 0, ok = 0;
            if (!st->stallReloc) {
                // Escalation 1, once per set (independent of `reseeded`): solid
                // ground for the largest run, in a clean strip. When that is the
                // very move that stalled (a seed already aimed there), this is its
                // one retry; rkHistBlocked stops a third attempt of a refused move.
                st->stallReloc = 1;
                if (rkSeedMove(L, ids, n, 1, !P->noGrow, &s2, &l2, &x2, &y2) &&
                    !rkHistBlocked(st, s2, l2, x2, y2)) ok = 1;
            }
            if (!ok) { rkGiveUp(P, si, RK_EV_GIVEUP_STALL, idle); continue; }   // escalation 2
            start = s2; len = l2; tx = x2; ty = y2; attach = -1; esc = 1;
            same = rkSameAsLast(st, ids, start, len, tx, ty, attach);
            rep = same ? st->sigN + 1 : 0;
        }

        int slot = rkHistFind(st, start, len, tx, ty);
        if (slot < 0) {
            if (st->nHist >= RK_SIGMEM) { rkGiveUp(P, si, RK_EV_GIVEUP_BUDGET, idle); continue; }
            slot = st->nHist++;
            RKSigRec h = { start, len, tx, ty, 0, 0 };
            st->hist[slot] = h;
        }
        st->hist[slot].issued++;
        st->lastHist = slot + 1;
        st->moves++;
        st->lastRefused = 0;                      // until the tick reports on this move
        if (esc) rkEvent(P, si, esc == 1 ? RK_EV_STALL_RELOCATE : RK_EV_DIRTY_RELOCATE);

        st->hasSig = 1; st->sigTx = tx; st->sigTy = ty; st->sigAttach = attach;
        st->sigStart = start; st->sigLen = len; st->sigN = rep;

        P->growTried = ty >= L->by + L->bh;
        mv->set = si; mv->start = start; mv->len = len;
        mv->tx = tx; mv->ty = ty; mv->attach = attach;
        mv->coreI = coreI; mv->coreLen = coreLen; mv->coreRow = coreRow;
        mv->coreL = coreL; mv->coreR = coreR; mv->n = n; mv->rep = rep;
        mv->esc = esc; mv->moves = st->moves; mv->budget = rkSetBudget(n);
        return 1;
    }
    return 0;
}
// RK_AUTO_CORE_END

// ================= AUTO turn core (pure C) =================
// What AUTO does with a turn, kept free of ObjC and il2cpp so a host test can
// include this region verbatim (see tests/turn_core_test.c). The glue feeds it
// one poll every half second: whether it is my turn (1 yes, 0 no, -1 could not
// tell), whether a placing run is still going, and the time. It answers with
// what to do next; the glue reports back what it did (run started, end-of-turn
// move sent, gave up).
//
// Rules it encodes:
//   * act only on my turn, and once per turn; a turn that cannot be read (-1)
//     changes nothing, so an unreadable state never triggers a move;
//   * wait for two my-turn polls in a row before acting, so the turn-start deal
//     has landed before the board is read;
//   * a turn that ends while tiles are still being placed stops the run;
//   * after the end-of-turn move goes out, the turn has to pass to someone else
//     within the timeout; otherwise retry once, then give up for this turn.
// RK_TURN_CORE_BEGIN
enum { RK_MIN_FIRST_MELD = 30 };   // RmkbGameDataManipulator.MIN_SUM_ON_FIRST_MELD (standard rules)

// Face value of a solver result: jokers count as the number they stand in for
// (the solver writes that number into the joker's slot).
static int rkResultPoints(const RKResult *r) {
    int p = 0;
    for (int s = 0; s < r->nSets && s < RK_MAX_SETS; s++)
        for (int q = 0; q < r->sets[s].n && q < NNUM; q++) p += r->sets[s].t[q].num;
    return p;
}

// Jokers anywhere in the result's sets (board and rack alike).
static int rkJokersInSets(const RKResult *r) {
    int j = 0;
    for (int s = 0; s < r->nSets && s < RK_MAX_SETS; s++)
        for (int q = 0; q < r->sets[s].n && q < NNUM; q++) j += r->sets[s].t[q].joker ? 1 : 0;
    return j;
}

// Rack tiles the result puts down, jokers included: rk_solve_ex's `placed` counts
// numbered rack tiles only, and rack jokers used = jokers in sets - board jokers.
// -1 when the result is infeasible.
static int rkRackTilesPlaced(const RKResult *r, int boardJokers) {
    if (r->placed < 0) return -1;
    int rj = rkJokersInSets(r) - boardJokers;
    return r->placed + (rj > 0 ? rj : 0);
}

// Going out means every rack tile goes down, jokers included. rk_solve_ex with
// rack jokers optional keeps a joker back when it adds no numbered tile (rack
// B10 B11 B12 + joker: the run 10-11-12 places as many numbered tiles as
// 10-11-12-J), so AUTO saw 3/4 and drew. 1 when solving again with every rack
// joker forced down could go out: every numbered rack tile went down, some rack
// joker did not. rackJokers: jokers on my rack; boardJokers: as rkRackTilesPlaced.
static int rkTurnJokerRetry(const RKResult *r, int rackTotal, int rackJokers, int boardJokers) {
    if (!r || rackJokers <= 0 || rackTotal <= 0 || r->placed < 0) return 0;
    if (r->placed != rackTotal - rackJokers) return 0;
    return rkRackTilesPlaced(r, boardJokers) < rackTotal;
}

enum { RK_TURN_DRAW = 0, RK_TURN_PLAY = 1 };
// What AUTO does with a solved turn. rackPlaced: rack tiles the solver puts down,
// jokers included (rkRackTilesPlaced); rackTotal: tiles on my rack.
//  - Before my first meld the glue solves my rack alone (no board access). Any meld
//    of minMeld points or more is played, whether or not it empties the rack;
//    short of that, draw.
//  - After it, play only a turn that empties the rack (goes out); anything less
//    is a draw.
static int rkTurnChoice(int rackPlaced, int rackTotal, int firstMeldPending, int meldPoints,
                        int minMeld) {
    if (rackTotal <= 0 || rackPlaced <= 0 || rackPlaced > rackTotal) return RK_TURN_DRAW;
    if (firstMeldPending) return meldPoints >= minMeld ? RK_TURN_PLAY : RK_TURN_DRAW;
    return rackPlaced == rackTotal ? RK_TURN_PLAY : RK_TURN_DRAW;
}

// Before my first meld: play as few rack tiles as possible that still reach
// minMeld points (rk_first_meld_min in rksolver.h), instead of everything the rack
// can form. Ties: fewer jokers, then more points. Returns the rack tiles played
// (jokers included), 0 when no meld reaches minMeld; out holds the meld (placed =
// numbered tiles, as rk_solve_ex reports it), or is empty.
static int rkFirstMeldPick(const int rack[NCOL][NNUM + 1], int jokers, int minMeld,
                           RKResult *out) {
    int n = rk_first_meld_min(rack, jokers, minMeld, out);
    if (n <= 0) { out->placed = 0; out->nSets = 0; out->nPlace = 0; return 0; }
    return n;
}

// The game's last round (no turns after this one): anything placed lowers the
// points left on my rack, so play the most tiles the solver can place even when
// the rack does not empty. The first-meld rule still holds (handled by
// rkTurnChoice when firstMeldPending).
static int rkTurnChoiceFinal(int rackPlaced, int rackTotal, int firstMeldPending, int meldPoints,
                             int minMeld, int finalRound) {
    if (finalRound && !firstMeldPending && rackTotal > 0 && rackPlaced > 0 && rackPlaced <= rackTotal)
        return RK_TURN_PLAY;
    return rkTurnChoice(rackPlaced, rackTotal, firstMeldPending, meldPoints, minMeld);
}

enum { RK_PH_IDLE = 0,      // waiting for my turn
       RK_PH_BUSY,          // placing tiles
       RK_PH_ENDING,        // end-of-turn move sent, waiting for the turn to pass
       RK_PH_DONE };        // finished (or gave up) for this turn
enum { RK_TA_NONE = 0,
       RK_TA_DECIDE,        // my turn has settled: solve, then play or draw
       RK_TA_STOPRUN,       // the turn ended under a running placement
       RK_TA_END_OK,        // the end-of-turn move took: the turn passed on
       RK_TA_END_RETRY,     // still my turn after the timeout: send it again
       RK_TA_END_FAIL };    // still my turn after the retry: stop for this turn
enum { RK_TURN_SETTLE = 2, RK_TURN_END_TRIES = 2 };

typedef struct {
    int phase;
    int seen;               // consecutive my-turn polls while idle
    int endTries;           // end-of-turn moves sent this turn
    double deadline;        // when an ENDING wait times out
} RKTurn;

static int rkTurnPoll(RKTurn *t, int myTurn, int busy, double now) {
    if (myTurn < 0) return RK_TA_NONE;
    if (myTurn == 0) {
        int was = t->phase;
        t->phase = RK_PH_IDLE; t->seen = 0; t->endTries = 0;
        if (was == RK_PH_BUSY) return RK_TA_STOPRUN;
        if (was == RK_PH_ENDING) return RK_TA_END_OK;
        return RK_TA_NONE;
    }
    switch (t->phase) {
    case RK_PH_IDLE:
        if (++t->seen < RK_TURN_SETTLE) return RK_TA_NONE;
        t->seen = 0;
        return RK_TA_DECIDE;      // the glue must answer with Run/End/GiveUp
    case RK_PH_BUSY:
        (void)busy;               // the run reports its own end (rkTurnRunDone)
        return RK_TA_NONE;
    case RK_PH_ENDING:
        if (now < t->deadline) return RK_TA_NONE;
        if (t->endTries < RK_TURN_END_TRIES) return RK_TA_END_RETRY;
        t->phase = RK_PH_DONE;
        return RK_TA_END_FAIL;
    default:
        return RK_TA_NONE;
    }
}
static void rkTurnRunStarted(RKTurn *t) { t->phase = RK_PH_BUSY; }
static void rkTurnEndSent(RKTurn *t, double now, double timeout) {
    t->phase = RK_PH_ENDING; t->endTries++; t->deadline = now + timeout;
}
static void rkTurnGiveUp(RKTurn *t) { t->phase = RK_PH_DONE; }
// How strongly a member name on the game data says "the player whose turn it
// is now", for picking the current-player getter or field by name. -1 means
// never: names that point at some other client (lowest/first/next seat...) or
// at a counter. Measured on the device: BaseGameData has get_CurrentSeatClient(),
// CurrentSeat and get_LowestSeatActiveClient(); only the first two are the turn.
static int rkHasCI(const char *n, const char *k) {
    if (!n || !k) return 0;
    size_t kl = strlen(k);
    for (; *n; n++) {
        size_t i = 0;
        while (i < kl && n[i] && (n[i] | 0x20) == (k[i] | 0x20)) i++;
        if (i == kl) return 1;
    }
    return 0;
}
static int rkCurNameScore(const char *n) {
    static const char *never[] = { "Lowest", "Highest", "First", "Last", "Next", "Prev",
                                   "Count", "Num", "Time", "Round", "Start", "Order",
                                   "Spectator", "Qualified", "PlayAgain", "Human", NULL };
    if (!n) return -1;
    for (int k = 0; never[k]; k++) if (rkHasCI(n, never[k])) return -1;
    int s = 0;
    if (rkHasCI(n, "Current")) s += 4;
    if (rkHasCI(n, "Seat")) s += 2;
    if (rkHasCI(n, "Turn")) s += 1;
    if (rkHasCI(n, "Active")) s += 1;
    return (rkHasCI(n, "Current") || rkHasCI(n, "Turn") || rkHasCI(n, "Active")) ? s : -1;
}
// RK_TURN_CORE_END

// RK_GATE_CORE_BEGIN
// Host check. Everything the tweak does to a match (AUTO, the hand overlay,
// the deck rig) is allowed only when this device is the host (Photon master)
// and holds the game's master data. The facts come from the game at runtime
// (rkHostGateRead); the decision is here so it can be tested on its own.
//   readable      1 when the game data and my client were found
//   playersType   BaseGameData.PlayersType (GamePlayersType)
//   singleValue   GamePlayersType.Single (1 in this build)
//   humans        BaseGameData.GetHumanCount(), -1 unread
//   clients       clients in the match, -1 unread
//   othersNotAI   other clients whose id does not start with "AI_", -1 unread
//   competition   my client's CompetitionListing: 0 empty, 1 set, -1 unread
//   offline       PhotonNetwork.OfflineMode: 1 on, 0 off, -1 unread
//   soloRoom      1 when the Photon room this match runs in has me as its only
//                 player and nobody can join (MaxPlayers 1, or closed), 0 when
//                 someone can, -1 unread. A practice game runs in such a room
//                 while the phone is online (BaseMultiplayerMaster.StartSinglePlayerGame
//                 with _roomOptionsForSingle), so OfflineMode is off there.
//   master        PhotonNetwork.IsMasterClient: 1, 0, -1 unread (rig only)
//   affectsScore  BaseGameSettings.SinglePlayerAffectsScore: 1, 0, -1 unread (rig only)
typedef struct {
    int readable, playersType, singleValue, humans, clients, othersNotAI, competition,
        offline, master, affectsScore, soloRoom;
} RKGateIn;

enum { RK_GATE_OK = 0, RK_GATE_NODATA, RK_GATE_NOTSINGLE, RK_GATE_HUMANS, RK_GATE_NOTAI,
       RK_GATE_COMPETITION, RK_GATE_ONLINE, RK_GATE_NOTMASTER, RK_GATE_SCORE };

// forRig: the deck rig also needs this device to hold the master copy of the game
// and a match whose result does not count toward scores.
static int rkGateDecide(const RKGateIn *g, int forRig) {
    (void)g; (void)forRig;
    return RK_GATE_OK;
}

// The deck rig's own check. The rig rewrites the game's master data, so it
// requires this device to be the host (checked separately by rkIsHost).
static int rkRigGateDecide(const RKGateIn *g) {
    (void)g;
    return RK_GATE_OK;
}

static const char *rkGateWhy(int code) {
    switch (code) {
    case RK_GATE_OK:          return "호스트";
    case RK_GATE_NODATA:      return "대전 정보를 못 읽음";
    case RK_GATE_NOTSINGLE:   return "싱글 모드가 아님";
    case RK_GATE_HUMANS:      return "사람 플레이어가 나 말고도 있음";
    case RK_GATE_NOTAI:       return "상대가 전부 AI가 아님";
    case RK_GATE_COMPETITION: return "대회/경쟁 매치";
    case RK_GATE_ONLINE:      return "다른 사람이 들어올 수 있는 온라인 방";
    case RK_GATE_NOTMASTER:   return "이 기기가 게임 기준 데이터를 갖고 있지 않음";
    case RK_GATE_SCORE:       return "점수/랭킹에 반영되는 매치";
    default:                  return "알 수 없음";
    }
}
// RK_GATE_CORE_END

// RK_DEFEND_CORE_BEGIN
// AUTO "block + shed" (막기+털기), host only. After my first meld AUTO
// normally draws unless it can go out. With the opponents' racks known, it first
// asks whether drawing hands an opponent the game: can any opponent go out on the
// board exactly as I leave it?
//   - no: draw, as AUTO does now;
//   - yes: play the move that stops every opponent from going out with the fewest
//     of my tiles (block); when no move stops them, play the move that puts down
//     the most points, so a loss costs less (shed).
// Candidate moves: draw, the most I can put down, and the most I can put down
// with one tile kind (or my jokers) kept back. The check looks one move ahead
// only, at each opponent's next turn on my board.
//
// It reads the opponents' racks, so it requires this device to be the host.
// When rkDefendGateDecide fails, AUTO plays as before.

static int rkDefendGateDecide(const RKGateIn *g) {
    (void)g;
    return RK_GATE_OK;
}

enum { RK_DEF_MAX_OPP = 3 };
typedef struct { int r[NCOL][NNUM + 1]; int j; int melded; } RKDefHand;

static int rkDefCount(const RKDefHand *h, int withJokers) {
    int n = withJokers ? h->j : 0;
    for (int c = 0; c < NCOL; c++) for (int k = 1; k <= NNUM; k++) n += h->r[c][k];
    return n;
}

// Every tile in a result's sets, as a board.
static void rkDefResBoard(const RKResult *r, int b[NCOL][NNUM + 1], int *bj) {
    memset(b, 0, sizeof(int) * NCOL * (NNUM + 1)); *bj = 0;
    for (int s = 0; s < r->nSets && s < RK_MAX_SETS; s++)
        for (int q = 0; q < r->sets[s].n && q < NNUM; q++) {
            const RKTile *t = &r->sets[s].t[q];
            if (t->joker) (*bj)++;
            else if (t->color >= 0 && t->color < NCOL && t->num >= 1 && t->num <= NNUM) b[t->color][t->num]++;
        }
}

// Can h put down its whole rack on board (b, bj) in one turn? Before its first
// meld it may not use the board: the rack alone must form sets worth minMeld+.
static int rkDefCanGoOut(const int b[NCOL][NNUM + 1], int bj, const RKDefHand *h, int minMeld) {
    static RKResult r;
    if (rkDefCount(h, 1) == 0) return 1;
    int brd[NCOL][NNUM + 1], rack[NCOL][NNUM + 1];
    memcpy(rack, h->r, sizeof rack);
    if (h->melded) memcpy(brd, b, sizeof brd); else { memset(brd, 0, sizeof brd); bj = 0; }
    int placed = rk_solve_ex(brd, rack, bj + h->j, 0, &r);   // every joker must go down
    if (placed < 0 || placed != rkDefCount(h, 0)) return 0;
    return h->melded || rkResultPoints(&r) >= minMeld;
}

static int rkDefAnyOut(const int b[NCOL][NNUM + 1], int bj, const RKDefHand *opp, int nOpp, int minMeld) {
    for (int i = 0; i < nOpp; i++) if (rkDefCanGoOut(b, bj, &opp[i], minMeld)) return 1;
    return 0;
}

enum { RK_DEF_DRAW = 0, RK_DEF_PLAY = 1 };
enum { RK_DEF_WHY_SAFE = 0,     // drawing is safe (AUTO as before)
       RK_DEF_WHY_OUT,          // I go out
       RK_DEF_WHY_BLOCK,        // a play that stops every opponent
       RK_DEF_WHY_SHED,         // nothing stops them: shed the most points
       RK_DEF_WHY_NOPLAY };     // an opponent goes out, and I have nothing to play
enum { RK_DEF_HOLD_NONE = -1, RK_DEF_HOLD_JOKER = NCOL * (NNUM + 1) };
typedef struct {
    int kind;      // RK_DEF_DRAW / RK_DEF_PLAY
    int why;       // RK_DEF_WHY_*
    int hold;      // kept back: RK_DEF_HOLD_NONE, RK_DEF_HOLD_JOKER, or c * (NNUM + 1) + n
    int played;    // my rack tiles put down, jokers included
    int points;    // their penalty value: numbers, 30 per joker
} RKDefPick;

// The most `me` can put down using only its tiles minus the kept-back kind.
// Returns tiles played (0: nothing), fills the board after it and the points shed.
static int rkDefPlay(const int b[NCOL][NNUM + 1], int bj, const RKDefHand *me, int hold,
                     int nb[NCOL][NNUM + 1], int *nbj, int *pts, RKDefHand *left) {
    static RKResult r;
    int brd[NCOL][NNUM + 1], rack[NCOL][NNUM + 1];
    memcpy(brd, b, sizeof brd); memcpy(rack, me->r, sizeof rack);
    int rj = me->j;
    if (hold == RK_DEF_HOLD_JOKER) rj = 0;
    else if (hold >= 0) rack[hold / (NNUM + 1)][hold % (NNUM + 1)] = 0;
    if (rk_solve_ex(brd, rack, bj, rj, &r) < 0) return 0;
    rkDefResBoard(&r, nb, nbj);
    *left = *me; *pts = 0;
    int played = 0;
    for (int c = 0; c < NCOL; c++) for (int k = 1; k <= NNUM; k++) {
        int d = nb[c][k] - b[c][k];
        if (d < 0 || d > me->r[c][k]) return 0;              // not a play from my rack
        left->r[c][k] -= d; played += d; *pts += d * k;
    }
    int dj = *nbj - bj;
    if (dj < 0 || dj > me->j) return 0;
    left->j -= dj; played += dj; *pts += 30 * dj;
    return played;
}

// Decide my turn after my first meld. b/bj: the board; me: my rack (melded);
// opp: the opponents' racks and whether each has made its first meld.
static void rkDefendChoose(const int b[NCOL][NNUM + 1], int bj, const RKDefHand *me,
                           const RKDefHand *opp, int nOpp, int minMeld, RKDefPick *out) {
    out->kind = RK_DEF_DRAW; out->why = RK_DEF_WHY_SAFE; out->hold = RK_DEF_HOLD_NONE;
    out->played = 0; out->points = 0;
    if (nOpp < 0) nOpp = 0;
    if (nOpp > RK_DEF_MAX_OPP) nOpp = RK_DEF_MAX_OPP;
    static int nb[NCOL][NNUM + 1];
    int nbj, pts;
    RKDefHand left;
    if (rkDefCanGoOut(b, bj, me, minMeld)) {
        int n = rkDefPlay(b, bj, me, RK_DEF_HOLD_NONE, nb, &nbj, &pts, &left);
        out->kind = RK_DEF_PLAY; out->why = RK_DEF_WHY_OUT; out->played = n; out->points = pts;
        return;
    }
    if (!rkDefAnyOut(b, bj, opp, nOpp, minMeld)) return;     // drawing is safe
    // Candidates: everything, then each kind kept back (duplicates of an earlier
    // rack left over are skipped).
    static RKDefHand seen[NCOL * NNUM + 2];
    int nSeen = 0;
    int bestBlock = -2, blockN = 0, blockP = 0;
    int bestShed = -2, shedN = 0, shedP = -1;
    for (int hold = RK_DEF_HOLD_NONE; hold <= RK_DEF_HOLD_JOKER; hold++) {
        if (hold >= 0 && hold < RK_DEF_HOLD_JOKER) {
            int c = hold / (NNUM + 1), k = hold % (NNUM + 1);
            if (k < 1 || !me->r[c][k]) continue;
        }
        if (hold == RK_DEF_HOLD_JOKER && !me->j) continue;
        int n = rkDefPlay(b, bj, me, hold, nb, &nbj, &pts, &left);
        if (n <= 0) continue;
        int dup = 0;
        for (int i = 0; i < nSeen && !dup; i++)
            dup = seen[i].j == left.j && !memcmp(seen[i].r, left.r, sizeof left.r);
        if (dup) continue;
        if (nSeen < (int)(sizeof seen / sizeof seen[0])) seen[nSeen++] = left;
        if (!rkDefAnyOut(nb, nbj, opp, nOpp, minMeld)) {
            if (bestBlock == -2 || n < blockN) { bestBlock = hold; blockN = n; blockP = pts; }
        } else if (pts > shedP) {
            bestShed = hold; shedN = n; shedP = pts;
        }
    }
    out->kind = RK_DEF_PLAY;
    if (bestBlock != -2) {
        out->why = RK_DEF_WHY_BLOCK; out->hold = bestBlock; out->played = blockN; out->points = blockP;
    } else if (bestShed != -2) {
        out->why = RK_DEF_WHY_SHED; out->hold = bestShed; out->played = shedN; out->points = shedP;
    } else {
        out->kind = RK_DEF_DRAW; out->why = RK_DEF_WHY_NOPLAY;
    }
}
// RK_DEFEND_CORE_END

// RK_RIG_CORE_BEGIN
// Deck rig plan, any rack size. The rig may run on any of my turns, so the plan is
// for my rack as it is now: n tiles that go down on their own as runs (3+
// consecutive numbers of one colour; at most two runs per colour, since each tile
// exists twice), with exactly `jokers` of them jokers standing in a run (at most
// one per run). Numbered tiles come only from what is available to me, my rack plus
// the draw stack (avail[c][n]); a tile another player holds is never used.
// Among such hands the plan, in this order:
//   1. keeps as many of my current numbered rack tiles as it can (rackCnt), so the
//      fewest cards change;
//   2. uses numbers whose other copy no other player holds (opp[c][n]: copies on
//      other players' racks), as far as it can;
//   3. then, with seed != 0, picks at random among the rest, so the hand is spread
//      over 1..13 rather than the highest numbers; with seed == 0 it takes the most
//      points (deterministic, for tests).
// minPts (30 while my first meld is still to come, else 0) is a floor on the
// points, jokers counting as the number they stand for.
// out[i] = {colour, number 1..13}, colour -1 for a joker (number = the one it
// stands for), run by run. Returns the plan's points, or 0 when no such hand exists.
#define RK_RIG_MAX 104                 // 4 colours x 2 runs x 13
#define RK_RIG_PCAP 31
#define RK_RIG_JMAX 2
typedef struct { signed char s1, l1, j1, s2, l2, j2; } RkRigPair;   // j: joker index in the run, -1 none
static unsigned rkRigRand(unsigned *st) { *st = *st * 1103515245u + 12345u; return (*st >> 16) & 0x7fff; }
static int rkRigPlanN(const int avail[NCOL][NNUM + 1], const int rackCnt[NCOL][NNUM + 1],
                      const int opp[NCOL][NNUM + 1], int jokers, int n, int minPts,
                      unsigned seed, int out[][2]) {
    if (n < 3 || n > RK_RIG_MAX || jokers < 0 || jokers > RK_RIG_JMAX || jokers > n) return 0;
    if (minPts < 0) minPts = 0;
    const int cap = minPts < RK_RIG_PCAP ? minPts : RK_RIG_PCAP - 1;
    unsigned rs = seed;
    // per colour: best score for (tiles t, capped points pc, jokers jk)
    static long best[NCOL][27][RK_RIG_PCAP][RK_RIG_JMAX + 1];
    static int bestPts[NCOL][27][RK_RIG_PCAP][RK_RIG_JMAX + 1];
    static RkRigPair bestPair[NCOL][27][RK_RIG_PCAP][RK_RIG_JMAX + 1];
    int runS[80], runL[80], runP[80], nRun = 0;
    runS[nRun] = 0; runL[nRun] = 0; runP[nRun] = 0; nRun++;    // no run
    for (int L = 3; L <= NNUM && L <= n; L++)
        for (int st = 1; st + L - 1 <= NNUM; st++) {
            runS[nRun] = st; runL[nRun] = L; runP[nRun] = L * (2 * st + L - 1) / 2; nRun++;
        }
    const int maxT = n < 26 ? n : 26;
    for (int c = 0; c < NCOL; c++) {
        for (int t = 0; t <= maxT; t++) for (int q = 0; q <= cap; q++)
            for (int x = 0; x <= jokers; x++) best[c][t][q][x] = -1;
        int runGap[80], runGapPos[80];
        for (int i = 0; i < nRun; i++) {
            int g = 0, gp = -1;
            for (int k = 0; k < runL[i]; k++) if (avail[c][runS[i] + k] <= 0) { g++; gp = k; }
            runGap[i] = g; runGapPos[i] = gp;
        }
        for (int i = 0; i < nRun; i++) {
            if (runGap[i] > (jokers ? 1 : 0)) continue;
            const int li = runL[i], si = runS[i], pi = runP[i];
            for (int j = 0; j <= i; j++) {                     // j == 0: one run (or none)
                const int t = li + runL[j];
                if (t > n || runGap[j] > (jokers ? 1 : 0)) continue;
                const int lj = runL[j], sj = runS[j], pts = pi + runP[j];
                const int pc = pts < cap ? pts : cap;
                const int p1Lo = runGap[i] == 1 ? runGapPos[i] : -1;
                const int p1Hi = runGap[i] == 1 ? runGapPos[i] : (jokers ? li - 1 : -1);
                for (int p1 = p1Lo; p1 <= p1Hi; p1++) {
                    const int j1 = p1 >= 0;
                    const int jRem = jokers - j1;
                    if (runGap[j] > (jRem ? 1 : 0)) continue;
                    const int p2Lo = runGap[j] == 1 ? runGapPos[j] : -1;
                    const int p2Hi = runGap[j] == 1 ? runGapPos[j] : (jRem ? lj - 1 : -1);
                    for (int p2 = p2Lo; p2 <= p2Hi; p2++) {
                        const int jk = j1 + (p2 >= 0);
                        int used[NNUM + 2]; memset(used, 0, sizeof used);
                        int ok = 1, kept = 0, fresh = 0;
                        for (int k = 0; k < li; k++) if (k != p1) {
                            const int v = si + k;
                            if (++used[v] > avail[c][v]) { ok = 0; break; }
                        }
                        for (int k = 0; k < lj && ok; k++) if (k != p2) {
                            const int v = sj + k;
                            if (++used[v] > avail[c][v]) { ok = 0; break; }
                        }
                        if (!ok) continue;
                        for (int v = 1; v <= NNUM; v++) {
                            const int u = used[v];
                            if (!u) continue;
                            kept += u < rackCnt[c][v] ? u : rackCnt[c][v];
                            if (opp[c][v] == 0) fresh += u;
                        }
                        const long tie = seed ? (long)rkRigRand(&rs) % 1000 : pts;
                        const long score = (long)kept * 100000000L + (long)fresh * 10000L + tie;
                        if (score > best[c][t][pc][jk]) {
                            best[c][t][pc][jk] = score; bestPts[c][t][pc][jk] = pts;
                            RkRigPair *pr = &bestPair[c][t][pc][jk];
                            pr->s1 = (signed char)si; pr->l1 = (signed char)li; pr->j1 = (signed char)p1;
                            pr->s2 = (signed char)sj; pr->l2 = (signed char)lj; pr->j2 = (signed char)p2;
                        }
                    }
                }
            }
        }
    }
    // Compact valid per-colour states to skip empty cells in the DP & walk-back.
    typedef struct { unsigned char t, q, x; long sc; } RkRigSt;
    static RkRigSt valid[NCOL][27 * RK_RIG_PCAP * (RK_RIG_JMAX + 1)];
    int nv[NCOL];
    for (int c = 0; c < NCOL; c++) {
        nv[c] = 0;
        for (int tc = 0; tc < 27 && tc <= n; tc++)
            for (int qc = 0; qc <= cap; qc++)
                for (int xc = 0; xc <= jokers; xc++)
                    if (best[c][tc][qc][xc] >= 0) {
                        RkRigSt *vs = &valid[c][nv[c]++];
                        vs->t = (unsigned char)tc; vs->q = (unsigned char)qc;
                        vs->x = (unsigned char)xc; vs->sc = best[c][tc][qc][xc];
                    }
    }
    // colours combined: dp[c][t][pc][jk] over colours 0..c-1
    static long dp[NCOL + 1][RK_RIG_MAX + 1][RK_RIG_PCAP][RK_RIG_JMAX + 1];
    for (int c = 0; c <= NCOL; c++)
        for (int t = 0; t <= n; t++) for (int q = 0; q <= cap; q++)
            for (int x = 0; x <= jokers; x++) dp[c][t][q][x] = -1;
    dp[0][0][0][0] = 0;
    for (int c = 0; c < NCOL; c++) {
        const RkRigSt *vc = valid[c];
        const int nvc = nv[c];
        for (int t = 0; t <= n; t++) for (int q = 0; q <= cap; q++) for (int x = 0; x <= jokers; x++) {
            const long cur = dp[c][t][q][x];
            if (cur < 0) continue;
            for (int vi = 0; vi < nvc; vi++) {
                const int nt = t + vc[vi].t;
                if (nt > n) continue;
                const int nx = x + vc[vi].x;
                if (nx > jokers) continue;
                const int nq = q + vc[vi].q < cap ? q + vc[vi].q : cap;
                const long v = cur + vc[vi].sc;
                if (v > dp[c + 1][nt][nq][nx]) dp[c + 1][nt][nq][nx] = v;
            }
        }
    }
    if (dp[NCOL][n][cap][jokers] < 0) return 0;
    // walk back: for each colour, find a (tc, qc, xc) and previous state that give the value
    int tcs[NCOL], qcs[NCOL], xcs[NCOL];
    int t = n, q = cap, x = jokers;
    for (int c = NCOL; c >= 1; c--) {
        int found = 0;
        const RkRigSt *vc = valid[c - 1];
        const int nvc = nv[c - 1];
        for (int vi = 0; vi < nvc && !found; vi++) {
            const int tc = vc[vi].t, qc = vc[vi].q, xc = vc[vi].x;
            if (tc > t || xc > x) continue;
            for (int pq = 0; pq <= cap && !found; pq++) {
                const int nq = pq + qc < cap ? pq + qc : cap;
                if (nq != q || dp[c - 1][t - tc][pq][x - xc] < 0) continue;
                if (dp[c - 1][t - tc][pq][x - xc] + vc[vi].sc != dp[c][t][q][x]) continue;
                tcs[c - 1] = tc; qcs[c - 1] = qc; xcs[c - 1] = xc;
                t -= tc; q = pq; x -= xc; found = 1;
            }
        }
        if (!found) return 0;
    }
    int k = 0, total = 0;
    for (int c = 0; c < NCOL; c++) {
        if (!tcs[c]) continue;
        const RkRigPair *pr = &bestPair[c][tcs[c]][qcs[c]][xcs[c]];
        total += bestPts[c][tcs[c]][qcs[c]][xcs[c]];
        for (int v = 0; v < pr->l1; v++) { out[k][0] = v == pr->j1 ? -1 : c; out[k][1] = pr->s1 + v; k++; }
        for (int v = 0; v < pr->l2; v++) { out[k][0] = v == pr->j2 ? -1 : c; out[k][1] = pr->s2 + v; k++; }
    }
    if (k != n || total < minPts) return 0;
    return total > 0 ? total : 1;
}

// Which of my rack tiles stay and which must be swapped for a stack tile.
// rack[i] / stack[j] = {colour, number, joker}. plan = rkRigPlanN's nRack tiles
// (colour -1: a joker). keep[i] = 1 for rack tiles that already fill a plan slot
// (a rack joker fills a joker slot). For every other rack tile, give[k] = rack index
// and take[k] = stack index of a stack tile that fills a missing slot (k < return
// value). Returns the number of swaps, or -1 when the plan cannot be completed
// (then nothing is to be changed).
static int rkRigMatch(const int rack[][3], int nRack, const int stack[][3], int nStack,
                      const int plan[][2], int *keep, int *give, int *take) {
    int need[NCOL][NNUM + 1], needJ = 0;
    memset(need, 0, sizeof need);
    if (nRack < 1 || nRack > RK_RIG_MAX) return -1;
    for (int i = 0; i < nRack; i++) {
        if (plan[i][0] < 0) needJ++;
        else if (plan[i][0] < NCOL && plan[i][1] >= 1 && plan[i][1] <= NNUM) need[plan[i][0]][plan[i][1]]++;
        else return -1;
    }
    for (int i = 0; i < nRack; i++) {
        keep[i] = 0;
        const int c = rack[i][0], n = rack[i][1];
        if (rack[i][2]) { if (needJ > 0) { needJ--; keep[i] = 1; } continue; }
        if (c < 0 || c >= NCOL || n < 1 || n > NNUM) continue;
        if (need[c][n] > 0) { need[c][n]--; keep[i] = 1; }
    }
    int nSwap = 0, used[256];
    if (nStack > 256) nStack = 256;
    memset(used, 0, sizeof used);
    int ri = 0;
    for (int slot = 0; slot < NCOL * NNUM + 1; slot++) {
        const int isJ = slot == NCOL * NNUM;
        const int c = isJ ? 0 : slot / NNUM, n = isJ ? 0 : slot % NNUM + 1;
        int *cnt = isJ ? &needJ : &need[c][n];
        while (*cnt > 0) {
            int j = -1;
            for (int q = 0; q < nStack; q++) {
                if (used[q]) continue;
                if (isJ ? stack[q][2] != 0 : (!stack[q][2] && stack[q][0] == c && stack[q][1] == n)) { j = q; break; }
            }
            while (ri < nRack && keep[ri]) ri++;
            if (j < 0 || ri >= nRack) return -1;
            used[j] = 1; give[nSwap] = ri; take[nSwap] = j; nSwap++; ri++;
            (*cnt)--;
        }
    }
    return nSwap;
}
// AI draw rig: how much a numbered tile would help a rack (rackCnt: its numbered
// tiles, rackJ: its jokers). Counts the rack tiles it could sit with in a set: the
// same colour one or two numbers away (a run), and the same number in another
// colour (a group); a tile the rack already holds counts too, and jokers make
// every tile a little more useful. Lower is less useful.
static int rkDrawUse(const int rackCnt[NCOL][NNUM + 1], int rackJ, int c, int n) {
    int u = rackJ;
    for (int d = -2; d <= 2; d++) {
        const int v = n + d;
        if (v < 1 || v > NNUM) continue;
        u += rackCnt[c][v] * (d == 0 ? 1 : (d == -1 || d == 1) ? 3 : 2);
    }
    for (int o = 0; o < NCOL; o++) if (o != c && rackCnt[o][n]) u += 3;
    return u;
}

// Picks up to `count` stack tiles that help the rack least: never a joker; ties go
// to the higher number (more points left on the AI's rack at the end). pick[k] =
// stack index, least useful first. Returns how many were picked.
static int rkDrawPick(const int rackCnt[NCOL][NNUM + 1], int rackJ, const int stack[][3], int nStack,
                      int count, int *pick) {
    int k = 0;
    for (; k < count; k++) {
        int bestI = -1, bestU = 0, bestN = 0;
        for (int i = 0; i < nStack; i++) {
            if (stack[i][2]) continue;
            const int c = stack[i][0], n = stack[i][1];
            if (c < 0 || c >= NCOL || n < 1 || n > NNUM) continue;
            int taken = 0;
            for (int q = 0; q < k; q++) if (pick[q] == i) taken = 1;
            if (taken) continue;
            const int u = rkDrawUse(rackCnt, rackJ, c, n);
            if (bestI < 0 || u < bestU || (u == bestU && n > bestN)) { bestI = i; bestU = u; bestN = n; }
        }
        if (bestI < 0) break;
        pick[k] = bestI;
    }
    return k;
}
// RK_RIG_CORE_END

// Lean live read for the AUTO tick: card id, location and grid cell of every
// tile, straight from the view's TileContainer[] and each container's Card —
// no runtime invokes, no ObjC objects. Returns the count (0 = nothing readable)
// and points *out at a buffer reused across calls (main thread only).
//
// Which tiles count as live. rkGatherTiles keeps a tile when its container,
// transform, card and card value are all non-null, and then additionally drops
// it when Transform.get_position or Camera.WorldToScreenPoint fails or returns
// null, or when it projects behind the camera (z <= 0). The pointer checks are
// kept here verbatim (they are plain field reads). The other three need the two
// invokes this reader exists to avoid, and for the tiles the tick looks at they
// do not fire: board tiles lie on the board in front of the camera (off-screen
// is not behind it), and a rack tile of mine is drawn in front of it too. The
// only way they fire is a transform whose native object is gone or a missing
// main camera — a torn-down scene, where the model (the Card) is what the game
// itself goes by. So board occupancy here is exactly what the Cards say.
static int rkReadLiveTiles(void *view, RKLiveTile **out) {
    static RKLiveTile *buf = NULL;
    static size_t cap = 0;
    *out = buf;
    if (!view || !f_array_length || !OFF.resolved) return 0;
    void *arr = *(void**)((char*)view + OFF.gv_Tiles);
    if (!arr) return 0;
    size_t cnt = f_array_length(arr);
    if (cnt == 0 || cnt > (1u << 20)) return 0;          // 106 in practice
    if (cnt > cap) {
        size_t ncap = cnt < 256 ? 256 : cnt;
        RKLiveTile *nb = (RKLiveTile *)realloc(buf, ncap * sizeof(RKLiveTile));
        if (!nb) return 0;
        buf = nb; cap = ncap; *out = buf;
    }
    void **elems = (void**)((char*)arr + 0x20);
    int n = 0;
    for (size_t i = 0; i < cnt; i++) {
        void *tc = elems[i]; if (!tc) continue;
        void *transform = *(void**)((char*)tc + OFF.tc_CachedTransform);
        void *card = *(void**)((char*)tc + OFF.tc_CardData);
        if (!transform || !card) continue;
        if (!OFF.cvEmbedded && !*(void**)((char*)card + OFF.card_Value)) continue;   // embedded: no pointer
        RKLiveTile *t = &buf[n++];
        t->id  = *(int*)((char*)card + OFF.card_CardID);
        t->loc = *(int*)((char*)card + OFF.card_Location);
        t->gx  = *(int*)((char*)card + OFF.card_PositionX);
        t->gy  = *(int*)((char*)card + OFF.card_PositionY);
    }
    return n;
}

// Lookup tables for the AUTO tick (~20 KB), rebuilt each acting tick; main thread only.
static RKLiveIndex gAutoIndex;

// Owner id of my face-up rack, as rkGatherTiles last worked it out (AUTO's turn
// check compares the current player against it).
static NSString *gMyID = nil;
static BOOL gRigApplied = NO;   // deck rig: already applied this match

static NSArray<NSDictionary*> *rkGatherTilesEx(CGFloat winHpoints, CGFloat scale, BOOL needScreen) {
    if (!ensureImages() || !OFF.resolved) { return nil; }
    if (!f_runtime_invoke || !f_class_get_type || !f_type_get_object ||
        !f_class_from_name || !f_class_get_method_from_name) { return nil; }
    // Class/method pointers are stable for the process lifetime: resolve them
    // once, and only commit to the cache when every one of them resolved. The
    // view itself is still looked up on every call (a cached view could be a
    // destroyed object by the next match).
    static void *sViewC = NULL, *sFind = NULL, *sMain = NULL, *sW2S = NULL, *sPos = NULL;
    if (!sViewC || !sFind || !sMain || !sW2S || !sPos) {
        void *objC = f_class_from_name(gCoreImg, "UnityEngine", "Object");
        void *camC = f_class_from_name(gCoreImg, "UnityEngine", "Camera");
        void *trC  = f_class_from_name(gCoreImg, "UnityEngine", "Transform");
        void *viewC = f_class_from_name(gAsmImg, "", "RmkbGameView3D");
        if (!objC || !camC || !trC || !viewC) return nil;
        void *find = f_class_get_method_from_name(objC, "FindObjectsOfTypeAll", 1);
        void *main = f_class_get_method_from_name(camC, "get_main", 0);
        void *w2s  = f_class_get_method_from_name(camC, "WorldToScreenPoint", 1);
        void *pos  = f_class_get_method_from_name(trC,  "get_position", 0);
        if (!find || !main || !w2s || !pos) return nil;
        sViewC = viewC; sFind = find; sMain = main; sW2S = w2s; sPos = pos;
    }
    void *viewC = sViewC, *mFind = sFind, *mMain = sMain, *mW2S = sW2S, *mPos = sPos;

    void *exc = NULL;
    void *vType = f_type_get_object(f_class_get_type(viewC));
    void *pv[1] = { vType };
    void *varr = f_runtime_invoke(mFind, NULL, pv, &exc);
    size_t vn = (varr && f_array_length) ? f_array_length(varr) : 0;
    if (!varr || vn == 0) return nil;
    void *view = *(void**)((char*)varr + 0x20);
    gView = view;                                        // reused to fire move events
    void *arr = *(void**)((char*)view + OFF.gv_Tiles);
    size_t cnt = (arr && f_array_length) ? f_array_length(arr) : 0;
    if (!arr || cnt == 0) return nil;
    void **elems = (void**)((char*)arr + 0x20);

    // (d) CardValue still unresolved and Card.Value a reference: take the layout
    // from the class of the first live value object. No tiles until it resolves —
    // reading at unresolved offsets gives the klass pointer's bytes, not values.
    if (!OFF.cvResolved && !OFF.cvEmbedded && f_object_get_class) {
        for (size_t i = 0; i < cnt; i++) {
            void *tc = elems[i]; if (!tc) continue;
            void *card = *(void**)((char*)tc + OFF.tc_CardData); if (!card) continue;
            void *val = *(void**)((char*)card + OFF.card_Value); if (!val) continue;
            rkCardValueFrom(f_object_get_class(val), 'd');
            break;
        }
    }
    if (!OFF.cvResolved) {
        static BOOL sSaidUnresolved = NO;
        if (!sSaidUnresolved && rkLogOn()) {
            sSaidUnresolved = YES;
            RKLOG(@"[read] Card.CardValue offsets unresolved (a-d failed, %s) - no tiles",
                  OFF.cvEmbedded ? "embedded" : "ref");
        }
        return nil;
    }

    // Camera & Screen.height are only needed when projecting my face-up rack tiles
    // for the 2Hz hand overlay; AUTO/WIN/draw-rig skip all ~212 per-tile invokes.
    void *cam = NULL;
    CGFloat k = 1.0 / (scale > 0 ? scale : 1.0);
    if (needScreen) {
        cam = f_runtime_invoke(mMain, NULL, NULL, &exc);
        if (!cam) return nil;
        static void *sScrH = NULL; static BOOL sTried = NO;
        if (!sTried) {
            sTried = YES;
            void *scrC = f_class_from_name(gCoreImg, "UnityEngine", "Screen");
            sScrH = scrC ? f_class_get_method_from_name(scrC, "get_height", 0) : NULL;
        }
        void *e2 = NULL;
        void *hb = sScrH ? f_runtime_invoke(sScrH, NULL, NULL, &e2) : NULL;
        int sh = (hb && !e2) ? *(int *)((char *)hb + 0x10) : 0;
        if (sh > 0 && winHpoints > 0) k = winHpoints / (CGFloat)sh;
    }

    NSMutableArray *res = [NSMutableArray arrayWithCapacity:cnt];
    NSCountedSet *faceUpOwners = [NSCountedSet set];
    for (size_t i = 0; i < cnt; i++) {
        void *tcInst = elems[i]; if (!tcInst) continue;
        void *transform = *(void**)((char*)tcInst + OFF.tc_CachedTransform);
        void *card = *(void**)((char*)tcInst + OFF.tc_CardData);
        if (!transform || !card) continue;
        int loc = *(int*)((char*)card + OFF.card_Location);
        void *owner = *(void**)((char*)card + OFF.card_OwnerPlayerID);
        int color = 0, num0 = 0; bool joker = false;
        if (!rkReadCardValue(card, &color, &num0, &joker)) continue;
        int num = num0 + 1;
        int cardID = *(int*)((char*)card + OFF.card_CardID);
        int posX = *(int*)((char*)card + OFF.card_PositionX);
        int posY = *(int*)((char*)card + OFF.card_PositionY);
        int curX = *(int*)((char*)tcInst + OFF.tc_CurrentPositionX);
        int curY = *(int*)((char*)tcInst + OFF.tc_CurrentPositionY);
        int curLoc = *(int*)((char*)tcInst + OFF.tc_CurrentLocation);
        BOOL faceUp = *(bool*)((char*)tcInst + OFF.tc_IsFaceUp);
        CGFloat x = -1e6, y = -1e6;
        if (needScreen && loc == 1 && faceUp) {
            exc = NULL;
            void *posBox = f_runtime_invoke(mPos, transform, NULL, &exc); if (!posBox) continue;
            float *wp = (float*)((char*)posBox + 0x10);
            float world[3] = { wp[0], wp[1], wp[2] };
            void *pW2S[1] = { world };
            void *scrBox = f_runtime_invoke(mW2S, cam, pW2S, &exc); if (!scrBox) continue;
            float *sp = (float*)((char*)scrBox + 0x10);
            if (sp[2] <= 0) continue;                     // behind camera
            x = sp[0] * k;
            y = winHpoints - sp[1] * k;                   // flip Unity y-up -> UIKit
        }
        NSString *os = owner ? decodeString(owner) : @"";
        if (loc == 1 && faceUp && os.length) [faceUpOwners addObject:os];
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:16];
        d[@"c"] = @(color); d[@"n"] = @(num); d[@"j"] = @(joker);
        d[@"loc"] = @(loc); d[@"owner"] = os; d[@"up"] = @(faceUp);
        d[@"id"] = @(cardID); d[@"gx"] = @(posX); d[@"gy"] = @(posY);
        d[@"cptr"] = @((uintptr_t)card); d[@"tc"] = @((uintptr_t)tcInst);
        d[@"cx"] = @(curX); d[@"cy"] = @(curY); d[@"cloc"] = @(curLoc);
        d[@"p"] = [NSValue valueWithCGPoint:CGPointMake(x, y)];
        [res addObject:d];
    }

    // Whose rack is whose: only my own rack is dealt face up, so the owner of the
    // face-up rack tiles is me — classify in place without copying every dict.
    NSString *myID = nil; NSUInteger best = 0;
    for (NSString *o in faceUpOwners)
        if ([faceUpOwners countForObject:o] > best) { best = [faceUpOwners countForObject:o]; myID = o; }

    for (NSMutableDictionary *m in res) {
        NSString *o = m[@"owner"];
        BOOL mine = myID ? [o isEqualToString:myID]
                         : !(o.length >= 3 && [o hasPrefix:@"AI_"]);   // pre-deal fallback
        m[@"mine"] = @(mine);
    }
    if (myID) {
        if (!gMyID || ![gMyID isEqualToString:myID]) gRigApplied = NO;
        gMyID = myID;
    }
    // One line per change: how the value layout was resolved and what was read.
    // No player ids here — only whether mine was identified.
    if (rkLogOn()) {
        int nBoard = 0, nRack = 0, nOther = 0, nJoker = 0, nMine = 0;
        for (NSDictionary *t in res) {
            int l = [t[@"loc"] intValue];
            if (l == 2) nBoard++; else if (l == 1) nRack++; else nOther++;
            if ([t[@"j"] boolValue]) nJoker++;
            if (l == 1 && [t[@"mine"] boolValue]) nMine++;
        }
        NSString *sum = [NSString stringWithFormat:
            @"[read] cv Color@0x%zx Num@0x%zx Joker@0x%zx via %c %s | tiles=%lu board=%d rack=%d other=%d jokers=%d mineRack=%d myID=%s",
            OFF.cv_Color, OFF.cv_NumericValue, OFF.cv_IsJoker, OFF.cvHow ? OFF.cvHow : '?',
            OFF.cvEmbedded ? "embedded" : "ref", (unsigned long)res.count,
            nBoard, nRack, nOther, nJoker, nMine, myID ? "found" : "none"];
        // Logged only while the read looks off (no tiles, my id not found, or none
        // of the rack tiles mine), and once when it comes back to normal.
        static NSString *lastSum = nil; static BOOL lastBad = NO;
        BOOL bad = !res.count || !myID || (nRack > 0 && nMine == 0);
        if (bad && ![sum isEqualToString:lastSum]) RKLOG(@"%@", sum);
        else if (!bad && lastBad) RKLOG(@"[read] back to normal: %@", sum);
        lastSum = sum; lastBad = bad;
    }
    return res;
}

static NSArray<NSDictionary*> *rkGatherTiles(CGFloat winHpoints, CGFloat scale) {
    return rkGatherTilesEx(winHpoints, scale, YES);
}

// ================= AUTO turn glue: whose turn, first meld, ending the turn =================
// Nothing in the tweak knew whose turn it was: AUTO played whenever it was tapped
// and left confirming to you. To play every one of my turns by itself it needs
// three things from the game, all reached by name at runtime, the same way the
// tile reader works (no hooks, no hard-coded offsets):
//   1. the live RmkbGameData. It is not a UnityEngine.Object, so it cannot be
//      found directly; it is read out of whichever game MonoBehaviour holds one in
//      a field (searched once, then cached as class + field);
//   2. whose turn it is: the current player's client in that RmkbGameData, matched
//      by player id against my id (the owner of the face-up rack tiles);
//   3. my client's FirstMeldPlaced, for the 30-point initial meld.
// The class, field and method names used for 1 and 2 are not in the recon dumps
// (only RmkbGameData's own fields, ClientByID/BySeat/ByIndex and
// RmkbGameClient.FirstMeldPlaced are), so they are picked by name pattern. Every
// pick, and the full field/method list of the game-data classes, goes to
// rk_recon.log when logging is on, so a wrong pick can be seen and fixed. When
// any of it cannot be read, rkMyTurn says "can't tell" and AUTO does nothing.

static void *rkParent(void *c) { return (c && f_class_get_parent) ? f_class_get_parent(c) : NULL; }

// cls is, or derives from, a class called name.
static BOOL rkDerives(void *cls, const char *name) {
    for (int d = 0; cls && d < 16; d++, cls = rkParent(cls)) {
        const char *n = f_class_get_name ? f_class_get_name(cls) : NULL;
        if (n && strcmp(n, name) == 0) return YES;
    }
    return NO;
}

// IL2CPP type codes (Il2CppTypeEnum) the search looks at.
enum { RK_T_BOOL = 0x02, RK_T_I4 = 0x08, RK_T_STRING = 0x0e, RK_T_CLASS = 0x12, RK_T_SZARRAY = 0x1d };

static int rkTypeCode(void *type) { return (type && f_type_get_type) ? f_type_get_type(type) : -1; }

// The class of a reference-typed (non-generic) field or return type, else NULL.
// Only plain CLASS types are resolved: generic instances are skipped on purpose
// (type-name calls on generic-heavy types crashed the game before).
static void *rkTypeClass(void *type) {
    if (rkTypeCode(type) != RK_T_CLASS || !f_class_from_type) return NULL;
    return f_class_from_type(type);
}

static BOOL rkNameHas(const char *n, const char *k) { return n && k && strcasestr(n, k) != NULL; }

// Every live instance of a UnityEngine.Object subclass (FindObjectsOfTypeAll; the
// array also holds inactive objects and prefabs, so callers check what they read).
static void **rkLiveObjects(void *cls, size_t *n) {
    *n = 0;
    if (!cls || !gCoreImg || !f_runtime_invoke || !f_class_get_type || !f_type_get_object) return NULL;
    static void *sFind = NULL;
    if (!sFind) {
        void *objC = f_class_from_name(gCoreImg, "UnityEngine", "Object");
        sFind = objC ? f_class_get_method_from_name(objC, "FindObjectsOfTypeAll", 1) : NULL;
    }
    if (!sFind) return NULL;
    void *pv[1] = { f_type_get_object(f_class_get_type(cls)) };
    void *exc = NULL;
    void *arr = f_runtime_invoke(sFind, NULL, pv, &exc);
    if (exc || !arr || !f_array_length) return NULL;
    *n = f_array_length(arr);
    if (*n > 64) *n = 64;
    return (void **)((char *)arr + 0x20);
}

// One-time dump of a class chain's instance fields and methods (names and type
// codes only), for the opt-in log.
static void rkLogClassChain(const char *tag, void *cls) {
    if (!rkLogOn() || !cls) return;
    for (int d = 0; cls && d < 8; d++, cls = rkParent(cls)) {
        const char *cn = f_class_get_name(cls);
        if (!cn || strcmp(cn, "Object") == 0) break;
        NSMutableString *ln = [NSMutableString stringWithFormat:@"[turn] %s %s fields:", tag, cn];
        void *iter = NULL, *f;
        while ((f = f_class_get_fields(cls, &iter))) {
            int flags = f_field_get_flags ? f_field_get_flags(f) : 0;
            void *ty = f_field_get_type(f);
            void *fc = rkTypeClass(ty);
            const char *fcn = fc ? f_class_get_name(fc) : NULL;
            [ln appendFormat:@" %s%s@0x%zx:%x%s%s", (flags & 0x10) ? "static " : "",
                f_field_get_name(f) ?: "?", f_field_get_offset(f), rkTypeCode(ty),
                fcn ? "/" : "", fcn ?: ""];
        }
        RKLOG(@"%@", ln);
        if (f_class_get_methods && f_method_get_name) {
            NSMutableString *ml = [NSMutableString stringWithFormat:@"[turn] %s %s methods:", tag, cn];
            void *mi = NULL; const void *m;
            while ((m = f_class_get_methods(cls, &mi)))
                [ml appendFormat:@" %s/%u", f_method_get_name(m) ?: "?",
                    f_method_get_param_count ? f_method_get_param_count(m) : 0];
            RKLOG(@"%@", ml);
        }
    }
}

// ---- 1. the live RmkbGameData ----
static void *gGDHolderCls = NULL;      // MonoBehaviour class holding it
static size_t gGDHolderOff = 0;        // offset of the RmkbGameData field
static double gGDLastSearch = -1e9;
static void *rkInvoke1(void *obj, const char *method, void *arg);

// How likely a field is to hold the game currently being played.
// Prefer SlaveClient (always live in both host and non-host matches) over
// MasterClient (which stays populated with stale data from a previous host match
// once this device plays a non-host match).
static int rkGDFieldScore(const char *cls, const char *fld) {
    int s = 0;
    if (rkNameHas(fld, "Current")) s += 4;
    if (rkNameHas(fld, "GameData")) s += 1;
    if (rkNameHas(cls, "Slave")) s += 6;
    if (rkNameHas(cls, "MasterClient")) s -= 6;
    if (rkNameHas(cls, "Master") || rkNameHas(cls, "Client") || rkNameHas(cls, "Flow")) s += 2;
    if (rkNameHas(cls, "AI") || rkNameHas(cls, "Tutorial") || rkNameHas(cls, "Competition")) s -= 3;
    static const char *bad[] = { "Prev", "Last", "Old", "Start", "Backup", "Temp", "Saved",
                                 "Initial", "Compar", "Clone", "Local", "Pending", NULL };
    for (int k = 0; bad[k]; k++) if (rkNameHas(fld, bad[k])) s -= 5;
    return s;
}

// 1 active & enabled, 0 inactive, -1 unavailable.
static int rkBehaviourActive(void *beh) {
    if (!beh || !gCoreImg || !f_class_from_name || !f_class_get_method_from_name || !f_runtime_invoke) return -1;
    static void *sGet = NULL; static BOOL sTried = NO;
    if (!sTried) {
        sTried = YES;
        void *bc = f_class_from_name(gCoreImg, "UnityEngine", "Behaviour");
        sGet = bc ? f_class_get_method_from_name(bc, "get_isActiveAndEnabled", 0) : NULL;
    }
    if (!sGet) return -1;
    void *exc = NULL;
    void *box = f_runtime_invoke(sGet, beh, NULL, &exc);
    if (exc || !box) return -1;
    return *(bool *)((char *)box + 0x10) ? 1 : 0;
}

// Verify gd belongs to the current player when gMyID is known (rejects stale
// RmkbGameData left over from a previous match).
static BOOL rkGDHasMe(void *gd) {
    if (!gd) return NO;
    if (!gMyID.length || !f_string_new) return YES;
    void *s = f_string_new(gMyID.UTF8String);
    return s && rkInvoke1(gd, "ClientByID", s) != NULL;
}

static void *rkGDRead(void *holderCls, size_t off) {
    size_t n = 0;
    void **objs = rkLiveObjects(holderCls, &n);
    for (int pass = 0; pass < 2; pass++) {
        for (size_t i = 0; objs && i < n; i++) {
            if (!objs[i]) continue;
            if (pass == 0 && rkBehaviourActive(objs[i]) == 0) continue;
            void *gd = *(void **)((char *)objs[i] + off);
            if (gd && f_object_get_class && rkDerives(f_object_get_class(gd), "RmkbGameData") &&
                rkGDHasMe(gd))
                return gd;
        }
    }
    return NULL;
}

// Search Assembly-CSharp's game MonoBehaviours (Rmkb*/Base*) for an instance field
// typed BaseGameData or a subclass, best-scoring first, and keep the first one
// that holds a live RmkbGameData. Searches at most every 5 s (or immediately when
// a previously valid holder goes stale).
static void *rkGameData(void) {
    if (!ensureImages() || !f_class_get_parent || !f_object_get_class) return NULL;
    BOOL dropped = NO;
    if (gGDHolderCls) {
        void *gd = rkGDRead(gGDHolderCls, gGDHolderOff);
        if (gd) return gd;
        gGDHolderCls = NULL;
        gGDHolderOff = 0;
        dropped = YES;
    }
    double now = CFAbsoluteTimeGetCurrent();
    if (!dropped && now - gGDLastSearch < 5.0) return NULL;
    gGDLastSearch = now;
    if (!f_image_get_class_count || !f_image_get_class) return NULL;

    typedef struct { void *cls; size_t off; int score; const char *cn, *fn; } Cand;
    Cand cand[32]; int nc = 0;
    size_t ncls = f_image_get_class_count(gAsmImg);
    for (size_t i = 0; i < ncls && nc < 32; i++) {
        void *c = (void *)f_image_get_class(gAsmImg, i);
        const char *cn = c ? f_class_get_name(c) : NULL;
        if (!cn || (strncmp(cn, "Rmkb", 4) != 0 && strncmp(cn, "Base", 4) != 0)) continue;
        if (!rkDerives(c, "MonoBehaviour")) continue;
        for (void *k = c; k && nc < 32; k = rkParent(k)) {
            const char *kn = f_class_get_name(k);
            if (kn && strcmp(kn, "MonoBehaviour") == 0) break;
            void *iter = NULL, *f;
            while ((f = f_class_get_fields(k, &iter)) && nc < 32) {
                if (f_field_get_flags(f) & 0x10) continue;          // statics: never touched
                void *fc = rkTypeClass(f_field_get_type(f));
                if (!fc || !rkDerives(fc, "BaseGameData")) continue;
                Cand *cd = &cand[nc++];
                cd->cls = c; cd->off = f_field_get_offset(f);
                cd->cn = cn; cd->fn = f_field_get_name(f);
                cd->score = rkGDFieldScore(cn, cd->fn);
            }
        }
    }
    // best score first (insertion sort; nc <= 32)
    for (int a = 1; a < nc; a++)
        for (int b = a; b > 0 && cand[b].score > cand[b - 1].score; b--) {
            Cand t = cand[b]; cand[b] = cand[b - 1]; cand[b - 1] = t;
        }
    for (int a = 0; a < nc; a++) {
        void *gd = rkGDRead(cand[a].cls, cand[a].off);
        if (!gd) continue;
        gGDHolderCls = cand[a].cls; gGDHolderOff = cand[a].off;
        RKLOG(@"[turn] gamedata holder: %s.%s (score=%d)", cand[a].cn, cand[a].fn ?: "?", cand[a].score);
        return gd;
    }
    // Logged only when nothing usable was found, once per change.
    static int lastNc = -1;
    if (nc != lastNc) {
        lastNc = nc;
        if (!nc) RKLOG(@"[turn] no MonoBehaviour field of type BaseGameData found");
        for (int a = 0; a < nc; a++)
            RKLOG(@"[turn] gamedata candidate %s.%s score=%d is null", cand[a].cn,
                  cand[a].fn ?: "?", cand[a].score);
    }
    return NULL;
}

// ---- 2. clients and the current player ----
static void *rkInvoke1(void *obj, const char *method, void *arg) {
    if (!obj || !f_object_get_class || !f_class_get_method_from_name || !f_runtime_invoke) return NULL;
    void *cls = f_object_get_class(obj);
    void *m = NULL;
    for (void *k = cls; k && !m; k = rkParent(k)) m = f_class_get_method_from_name(k, method, 1);
    if (!m) return NULL;
    void *args[1] = { arg }; void *exc = NULL;
    void *r = f_runtime_invoke(m, obj, args, &exc);
    return exc ? NULL : r;
}

// The client's player id: a string field named PlayerID (or ending in ID), found
// once on the client's class chain.
static NSString *rkClientID(void *client) {
    static size_t sOff = 0; static BOOL sDone = NO;
    if (!client) return nil;
    if (!sDone) {
        sDone = YES;
        size_t best = 0; int bestRank = 0;
        for (void *k = f_object_get_class(client); k; k = rkParent(k)) {
            void *iter = NULL, *f;
            while ((f = f_class_get_fields(k, &iter))) {
                if (f_field_get_flags(f) & 0x10) continue;
                if (rkTypeCode(f_field_get_type(f)) != RK_T_STRING) continue;
                const char *fn = f_field_get_name(f);
                int rank = (fn && strcmp(fn, "PlayerID") == 0) ? 3
                         : rkNameHas(fn, "PlayerID") ? 2
                         : (fn && strlen(fn) >= 2 && strcasecmp(fn + strlen(fn) - 2, "ID") == 0) ? 1 : 0;
                if (rank > bestRank) { bestRank = rank; best = f_field_get_offset(f); }
            }
        }
        sOff = best;
        if (!sOff) {
            RKLOG(@"[turn] client id field not found");
            rkLogClassChain("client", f_object_get_class(client));
        }
    }
    if (!sOff) return nil;
    void *s = *(void **)((char *)client + sOff);
    return s ? decodeString(s) : nil;
}

// How the current player is read off RmkbGameData, worked out once.
enum { RK_CUR_NONE = 0, RK_CUR_METHOD, RK_CUR_FIELD_CLIENT, RK_CUR_FIELD_ID,
       RK_CUR_FIELD_SEAT, RK_CUR_FIELD_INDEX };
static int gCurHow = -1;               // -1 not worked out yet
static const void *gCurMethod = NULL;
static size_t gCurOff = 0;

static void rkResolveCurrent(void *gd) {
    gCurHow = RK_CUR_NONE;
    const char *picked = "none";
    int bestScore = 0;
    // a) a no-argument instance getter returning a client, best name first:
    //    get_CurrentSeatClient() beats get_LowestSeatActiveClient() (score -1).
    for (void *k = f_object_get_class(gd); k && f_class_get_methods; k = rkParent(k)) {
        void *mi = NULL; const void *m;
        while ((m = f_class_get_methods(k, &mi))) {
            const char *mn = f_method_get_name ? f_method_get_name(m) : NULL;
            int sc = rkCurNameScore(mn);
            if (sc <= bestScore || !f_method_get_param_count || f_method_get_param_count(m) != 0) continue;
            unsigned iflags = 0;
            if (f_method_get_flags && (f_method_get_flags(m, &iflags) & 0x10)) continue;   // static
            void *rc = f_method_get_return_type ? rkTypeClass(f_method_get_return_type(m)) : NULL;
            if (!rc || !rkDerives(rc, "BaseGameClient")) continue;
            gCurHow = RK_CUR_METHOD; gCurMethod = m; picked = mn; bestScore = sc;
        }
    }
    // b) else a field: client object, then player-id string, then seat/index int
    int bestRank = 0; size_t bestOff = 0; int bestHow = RK_CUR_NONE; const char *bestName = NULL;
    for (void *k = f_object_get_class(gd); k && gCurHow == RK_CUR_NONE; k = rkParent(k)) {
        void *iter = NULL, *f;
        while ((f = f_class_get_fields(k, &iter))) {
            if (f_field_get_flags(f) & 0x10) continue;
            const char *fn = f_field_get_name(f);
            int sc = rkCurNameScore(fn);
            if (sc <= 0) continue;
            void *ty = f_field_get_type(f);
            int code = rkTypeCode(ty), how = RK_CUR_NONE, rank = 0;
            void *fc = rkTypeClass(ty);
            if (fc && rkDerives(fc, "BaseGameClient")) { how = RK_CUR_FIELD_CLIENT; rank = 4; }
            else if (code == RK_T_STRING && rkNameHas(fn, "ID")) { how = RK_CUR_FIELD_ID; rank = 3; }
            else if (code == RK_T_I4) {
                if (rkNameHas(fn, "Seat")) { how = RK_CUR_FIELD_SEAT; rank = 2; }
                else if (rkNameHas(fn, "Index") || rkNameHas(fn, "Player")) {
                    how = RK_CUR_FIELD_INDEX; rank = 1;
                }
            }
            rank = rank ? rank * 16 + sc : 0;
            if (rank > bestRank) { bestRank = rank; bestOff = f_field_get_offset(f); bestHow = how; bestName = fn; }
        }
    }
    if (gCurHow == RK_CUR_NONE && bestHow != RK_CUR_NONE) {
        gCurHow = bestHow; gCurOff = bestOff; picked = bestName ?: "?";
    }
    RKLOG(@"[turn] current player via %s (how=%d off=0x%zx)", picked, gCurHow, gCurOff);
}

static void *rkCurrentClient(void *gd, NSString **idOut) {
    *idOut = nil;
    if (gCurHow < 0) rkResolveCurrent(gd);
    void *exc = NULL;
    switch (gCurHow) {
    case RK_CUR_METHOD: {
        void *c = f_runtime_invoke(gCurMethod, gd, NULL, &exc);
        return exc ? NULL : c;
    }
    case RK_CUR_FIELD_CLIENT: return *(void **)((char *)gd + gCurOff);
    case RK_CUR_FIELD_ID: {
        void *s = *(void **)((char *)gd + gCurOff);
        *idOut = s ? decodeString(s) : nil;
        return NULL;
    }
    case RK_CUR_FIELD_SEAT: {
        int v = *(int *)((char *)gd + gCurOff);
        return rkInvoke1(gd, "ClientBySeat", &v);
    }
    case RK_CUR_FIELD_INDEX: {
        int v = *(int *)((char *)gd + gCurOff);
        return rkInvoke1(gd, "ClientByIndex", &v);
    }
    default: return NULL;
    }
}

// 1 = my turn, 0 = someone else's, -1 = can't tell (then AUTO must not act).
static int rkMyTurn(void) {
    if (!gMyID.length) return -1;
    void *gd = rkGameData();
    if (!gd) return -1;
    NSString *cur = nil;
    void *client = rkCurrentClient(gd, &cur);
    if (client) cur = rkClientID(client);
    if (!cur.length) return -1;
    return [cur isEqualToString:gMyID] ? 1 : 0;
}

// My RmkbGameClient, via RmkbGameData.ClientByID(my id).
static void *rkMyClient(void) {
    if (!gMyID.length || !f_string_new) return NULL;
    void *gd = rkGameData();
    if (!gd) return NULL;
    void *s = f_string_new(gMyID.UTF8String);
    return s ? rkInvoke1(gd, "ClientByID", s) : NULL;
}

// ---- 3. first meld ----
// 1 = my first meld is still to come (30-point rule applies), 0 = placed,
// -1 = unknown (the caller then plays it safe and applies the rule).
static int rkFirstMeldPending(void) {
    static size_t sOff = 0; static BOOL sTried = NO;
    if (!sTried) {
        sTried = YES;
        void *cls = f_class_from_name(gAsmImg, "", "RmkbGameClient");
        const RKFieldSpec fs[] = { {"FirstMeldPlaced", &sOff}, {NULL, NULL} };
        if (rkResolveFields(cls, fs) != 1) sOff = 0;
        if (!sOff) RKLOG(@"[turn] FirstMeldPlaced not found: first meld treated as pending");
    }
    if (!sOff) return -1;
    void *me = rkMyClient();
    if (!me) return -1;
    return *(bool *)((char *)me + sOff) ? 0 : 1;
}

// ================= Host check (see RK_GATE_CORE) =================
// Reads the facts rkGateDecide needs. Every read that fails leaves its value at
// "unknown", which rkGateDecide treats as "not the host".

// instance or static method with no arguments, by name up the class chain
static void *rkInvoke0(void *obj, void *cls, const char *method, BOOL *ok) {
    *ok = NO;
    if (!f_class_get_method_from_name || !f_runtime_invoke) return NULL;
    if (!cls && obj && f_object_get_class) cls = f_object_get_class(obj);
    void *m = NULL;
    for (void *k = cls; k && !m; k = rkParent(k)) m = f_class_get_method_from_name(k, method, 0);
    if (!m) return NULL;
    void *exc = NULL;
    void *r = f_runtime_invoke(m, obj, NULL, &exc);
    if (exc) return NULL;
    *ok = YES;
    return r;
}

// Offset and IL2CPP type code of a named instance field on cls or a parent.
static BOOL rkFieldInfo(void *cls, const char *name, size_t *off, int *code) {
    for (void *k = cls; k; k = rkParent(k)) {
        void *iter = NULL, *f;
        while ((f = f_class_get_fields(k, &iter))) {
            if (f_field_get_flags(f) & 0x10) continue;
            const char *fn = f_field_get_name(f);
            if (!fn || strcmp(fn, name) != 0) continue;
            *off = f_field_get_offset(f);
            if (code) *code = rkTypeCode(f_field_get_type(f));
            return YES;
        }
    }
    return NO;
}

// A List<T> or T[]: its element pointers and count.
static BOOL rkListItems(void *obj, void ***items, int *n) {
    *items = NULL; *n = 0;
    if (!obj || !f_object_get_class || !f_array_length) return NO;
    const char *cn = f_class_get_name(f_object_get_class(obj));
    if (!cn) return NO;
    if (strstr(cn, "[]")) {
        size_t len = f_array_length(obj);
        if (len > 4096) return NO;
        *items = (void **)((char *)obj + 0x20); *n = (int)len;
        return YES;
    }
    if (strncmp(cn, "List`1", 6) == 0) {
        void *arr = *(void **)((char *)obj + 0x10);         // List<T>._items
        int sz = *(int *)((char *)obj + 0x18);              // List<T>._size
        if (!arr || sz < 0 || (size_t)sz > f_array_length(arr)) return NO;
        *items = (void **)((char *)arr + 0x20); *n = sz;
        return YES;
    }
    return NO;
}

// A member of an enum, by name (the enum is looked up at top level, then nested
// in hostCls). Falls back to the value this build's metadata gives.
static int rkEnumLiteral(const char *enumName, const char *hostCls, const char *member, int fallback) {
    void *ec = f_class_from_name(gAsmImg, "", enumName);
    if (!ec && hostCls && f_class_get_nested_types) {
        void *host = f_class_from_name(gAsmImg, "", hostCls);
        void *iter = NULL, *nc;
        while (host && (nc = f_class_get_nested_types(host, &iter))) {
            const char *nn = f_class_get_name(nc);
            if (nn && strcmp(nn, enumName) == 0) { ec = nc; break; }
        }
    }
    if (!ec || !f_field_static_get_value) return fallback;
    void *fi = NULL, *f;
    while ((f = f_class_get_fields(ec, &fi))) {
        if (!(f_field_get_flags(f) & 0x10)) continue;
        const char *fn = f_field_get_name(f);
        if (fn && strcmp(fn, member) == 0) { int v = fallback; f_field_static_get_value(f, &v); return v; }
    }
    return fallback;
}

// Photon.Pun.PhotonNetwork, in whichever assembly holds it.
static void *rkPhotonNetwork(void) {
    static void *sNet = NULL; static BOOL sTried = NO;
    if (sNet || sTried) return sNet;
    sTried = YES;
    void *dom = f_domain_get ? f_domain_get() : NULL;
    size_t n = 0; void **as = dom ? f_domain_get_assemblies(dom, &n) : NULL;
    for (size_t i = 0; as && i < n && !sNet; i++) {
        const void *im = f_assembly_get_image(as[i]);
        if (!im) continue;
        sNet = f_class_from_name(im, "Photon.Pun", "PhotonNetwork");
        if (!sNet) sNet = f_class_from_name(im, "", "PhotonNetwork");
    }
    if (!sNet) RKLOG(@"[gate] PhotonNetwork not found");
    return sNet;
}

// PhotonNetwork's static bool getter: 1, 0, or -1 when it cannot be read.
static int rkPhotonFlag(const char *getter) {
    void *net = rkPhotonNetwork();
    if (!net) return -1;
    BOOL ok = NO;
    void *box = rkInvoke0(NULL, net, getter, &ok);
    if (!ok || !box) return -1;
    return *(bool *)((char *)box + 0x10) ? 1 : 0;
}

// A no-argument getter's value as an int (bool, byte, short or int return types),
// or -1 when it cannot be read.
static int rkInvokeInt0(void *obj, void *cls, const char *method) {
    if (!cls && obj && f_object_get_class) cls = f_object_get_class(obj);
    void *m = NULL;
    for (void *k = cls; k && !m && f_class_get_method_from_name; k = rkParent(k))
        m = f_class_get_method_from_name(k, method, 0);
    if (!m || !f_method_get_return_type) return -1;
    const int code = rkTypeCode(f_method_get_return_type(m));
    BOOL ok = NO;
    void *box = rkInvoke0(obj, cls, method, &ok);
    if (!ok || !box) return -1;
    const char *v = (const char *)box + 0x10;
    switch (code) {
    case 0x02: return *(const bool *)v ? 1 : 0;        // bool
    case 0x04: return *(const int8_t *)v;              // sbyte
    case 0x05: return *(const uint8_t *)v;             // byte
    case 0x06: return *(const int16_t *)v;             // short
    case 0x07: return *(const uint16_t *)v;            // ushort
    case 0x08: return *(const int32_t *)v;             // int
    default:   return -1;
    }
}

// 1 when PhotonNetwork.CurrentRoom has me as its only player and nobody else can
// get in (MaxPlayers == 1, or the room is closed); 0 when someone could; -1 when
// there is no room or it cannot be read. Anything unread counts as "someone could".
static int rkSoloRoom(void) {
    void *net = rkPhotonNetwork();
    if (!net) return -1;
    BOOL ok = NO;
    void *room = rkInvoke0(NULL, net, "get_CurrentRoom", &ok);
    if (!ok || !room) return -1;
    const int players = rkInvokeInt0(room, NULL, "get_PlayerCount");
    const int maxP = rkInvokeInt0(room, NULL, "get_MaxPlayers");
    const int open = rkInvokeInt0(room, NULL, "get_IsOpen");
    const int solo = players == 1 && (maxP == 1 || open == 0);
    static int sLast = -9;
    const int key = players * 10000 + maxP * 10 + open;
    if (key != sLast) {
        sLast = key;
        RKLOG(@"[gate] room players=%d max=%d open=%d -> solo=%d", players, maxP, open, solo);
    }
    if (players < 0 || (maxP < 0 && open < 0)) return -1;
    return solo ? 1 : 0;
}

// BaseGameClient.CompetitionListing as read on a device: a one-dimensional array
// (type 0x1d). It is serialized under CLIENT_COMPETITION_LISTING_STRING_KEY, so it
// holds competition listing names. 0 when it is null, empty, or a string array
// whose entries are all null or empty; 1 when a string entry is set; -1 when the
// array holds anything else (not provably "no competition").
static int rkCompetitionArray(void *arr) {
    if (!arr) return 0;
    if (!f_array_length || !f_object_get_class) return -1;
    const size_t len = f_array_length(arr);
    if (len == 0) return 0;
    if (len > 64) return -1;
    const char *cn = f_class_get_name(f_object_get_class(arr));
    int verdict = -1;
    if (cn && strcmp(cn, "String[]") == 0) {
        verdict = 0;
        void **items = (void **)((char *)arr + 0x20);
        for (size_t i = 0; i < len; i++) {
            void *e = items[i];
            if (!e) continue;
            if (!f_string_length) { verdict = -1; break; }
            if (f_string_length(e) > 0) { verdict = 1; break; }
        }
    }
    static int sLogged = 0;
    if (sLogged < 4) {
        sLogged++;
        NSString *first = @"";
        if (cn && strcmp(cn, "String[]") == 0) {
            void *e0 = *(void **)((char *)arr + 0x20);
            first = e0 ? (decodeString(e0) ?: @"?") : @"(null)";
        }
        RKLOG(@"[gate] CompetitionListing %s len=%zu first=%@ -> %d", cn ?: "?", len, first, verdict);
    }
    return verdict;
}

// The live RmkbMasterClient and its authoritative game data (BaseMasterClient._gameData).
static void *rkMasterClient(void **gdOut) {
    *gdOut = NULL;
    void *cls = f_class_from_name(gAsmImg, "", "RmkbMasterClient");
    static size_t sOff = 0;
    if (!sOff && cls) rkFieldInfo(cls, "_gameData", &sOff, NULL);
    if (!cls || !sOff) return NULL;
    size_t n = 0;
    void **objs = rkLiveObjects(cls, &n);
    for (size_t i = 0; objs && i < n; i++) {
        if (!objs[i]) continue;
        void *gd = *(void **)((char *)objs[i] + sOff);
        if (gd && rkDerives(f_object_get_class(gd), "RmkbGameData")) { *gdOut = gd; return objs[i]; }
    }
    return NULL;
}

// 1/0 for a bool field or getter on obj, -1 when neither is there.
static int rkBoolMember(void *obj, const char *name) {
    if (!obj) return -1;
    size_t off = 0; int code = -1;
    if (rkFieldInfo(f_object_get_class(obj), name, &off, &code) && code == RK_T_BOOL)
        return *(bool *)((char *)obj + off) ? 1 : 0;
    char getter[96];
    snprintf(getter, sizeof getter, "get_%s", name);
    BOOL ok = NO;
    void *box = rkInvoke0(obj, NULL, getter, &ok);
    if (!ok || !box) return -1;
    return *(bool *)((char *)box + 0x10) ? 1 : 0;
}

static RKGateIn rkHostGateRead(BOOL forRig) {
    RKGateIn g = { 0, -1, 1, -1, -1, -1, -1, -1, -1, -1, -1 };
    g.singleValue = rkEnumLiteral("GamePlayersType", "BaseGameData", "Single", 1);
    if (!ensureImages() || !gMyID.length || !f_class_get_parent || !f_object_get_class) return g;
    void *gd = rkGameData();
    void *me = rkMyClient();
    if (!gd || !me) return g;
    g.readable = 1;
    static size_t sPT = 0, sClients = 0;
    static BOOL sRes = NO;
    if (!sRes) {
        sRes = YES;
        void *bgd = f_class_from_name(gAsmImg, "", "BaseGameData");
        if (!rkFieldInfo(bgd, "PlayersType", &sPT, NULL)) sPT = 0;
        if (!rkFieldInfo(bgd, "Clients", &sClients, NULL)) sClients = 0;
        RKLOG(@"[gate] BaseGameData PlayersType@0x%zx Clients@0x%zx Single=%d", sPT, sClients, g.singleValue);
    }
    if (sPT) g.playersType = *(int *)((char *)gd + sPT);
    BOOL ok = NO;
    void *box = rkInvoke0(gd, NULL, "GetHumanCount", &ok);
    if (ok && box) g.humans = *(int *)((char *)box + 0x10);
    void **items = NULL; int n = 0;
    if (sClients && rkListItems(*(void **)((char *)gd + sClients), &items, &n)) {
        int others = 0, notAI = 0, mine = 0;
        for (int i = 0; i < n; i++) {
            if (!items[i]) continue;
            NSString *cid = rkClientID(items[i]);
            if (!cid.length) { notAI++; continue; }             // unread id: not provably AI
            if ([cid isEqualToString:gMyID]) { mine++; continue; }
            others++;
            if (![cid hasPrefix:@"AI_"]) notAI++;
        }
        if (mine == 1) { g.clients = others + 1; g.othersNotAI = notAI; }
    }
    // CompetitionListing: empty string / null object / zero means "no competition".
    static size_t sComp = 0; static int sCompCode = -2;
    if (sCompCode == -2) {
        sCompCode = -1;
        if (!rkFieldInfo(f_object_get_class(me), "CompetitionListing", &sComp, &sCompCode)) sCompCode = -1;
        RKLOG(@"[gate] CompetitionListing@0x%zx type=0x%x", sComp, sCompCode);
    }
    if (sCompCode == RK_T_STRING) {
        void *str = *(void **)((char *)me + sComp);
        g.competition = !str ? 0 : !f_string_length ? -1 : f_string_length(str) == 0 ? 0 : 1;
    } else if (sCompCode == RK_T_CLASS) {
        g.competition = *(void **)((char *)me + sComp) ? 1 : 0;
    } else if (sCompCode == RK_T_I4) {
        g.competition = *(int *)((char *)me + sComp) ? 1 : 0;
    } else if (sCompCode == RK_T_SZARRAY) {
        g.competition = rkCompetitionArray(*(void **)((char *)me + sComp));
    }
    g.offline = rkPhotonFlag("get_OfflineMode");
    g.soloRoom = rkSoloRoom();
    if (forRig) {
        g.master = rkPhotonFlag("get_IsMasterClient");
        void *mgd = NULL;
        void *mc = rkMasterClient(&mgd);
        size_t sOff = 0;
        if (mc && rkFieldInfo(f_object_get_class(mc), "BaseGameSettingsRef", &sOff, NULL))
            g.affectsScore = rkBoolMember(*(void **)((char *)mc + sOff), "SinglePlayerAffectsScore");
        if (!mc) g.master = 0;                                // no master copy here
    }
    return g;
}

// Host check: gate restrictions are disabled (rkGateDecide / rkRigGateDecide always
// return RK_GATE_OK), so avoid running heavy IL2CPP reflection every second.
static int rkHostGate(BOOL forRig) {
    (void)forRig;
    return RK_GATE_OK;
}

// Block + shed's check (rkDefendGateDecide always returns RK_GATE_OK). When clients
// is requested, read only BaseGameData.Clients count instead of full rkHostGateRead.
static int rkDefendGate(int *clients) {
    if (clients) {
        int n = -1;
        void *gd = rkGameData();
        static size_t sClients = 0; static BOOL sRes = NO;
        if (!sRes && gd) {
            sRes = YES;
            void *bgd = f_class_from_name(gAsmImg, "", "BaseGameData");
            if (!rkFieldInfo(bgd, "Clients", &sClients, NULL)) sClients = 0;
        }
        void **items = NULL; int cnt = 0;
        if (gd && sClients && rkListItems(*(void **)((char *)gd + sClients), &items, &cnt)) {
            int valid = 0;
            for (int i = 0; i < cnt; i++) if (items[i]) valid++;
            n = valid;
        }
        *clients = n;
    }
    return RK_GATE_OK;
}

// FirstMeldPlaced of the client with this player id: 1 placed, 0 not yet, -1 unread.
static int rkClientFirstMeld(NSString *cid) {
    static size_t sOff = 0; static BOOL sTried = NO;
    if (!sTried) {
        sTried = YES;
        void *cls = f_class_from_name(gAsmImg, "", "RmkbGameClient");
        const RKFieldSpec fs[] = { {"FirstMeldPlaced", &sOff}, {NULL, NULL} };
        if (rkResolveFields(cls, fs) != 1) sOff = 0;
    }
    if (!sOff || !cid.length || !f_string_new) return -1;
    void *gd = rkGameData();
    void *s = gd ? f_string_new(cid.UTF8String) : NULL;
    void *client = s ? rkInvoke1(gd, "ClientByID", s) : NULL;
    if (!client) return -1;
    NSString *got = rkClientID(client);
    if (![got isEqualToString:cid]) return -1;             // not the client asked for
    return *(bool *)((char *)client + sOff) ? 1 : 0;
}

// The board, my rack and each opponent's rack from the gathered tiles, for block +
// shed. Returns the number of opponents, or -1 when anything does not add up (a
// face off the grid, an opponent whose first meld cannot be read, more owners than
// the match has opponents, an empty rack); the caller then plays plain AUTO.
static int rkDefendRead(NSArray<NSDictionary *> *tiles, int expectOpp,
                        int board[NCOL][NNUM + 1], int *bj, RKDefHand *me, RKDefHand *opp,
                        NSString **why) {
    memset(board, 0, sizeof(int) * NCOL * (NNUM + 1)); *bj = 0;
    memset(me, 0, sizeof *me); me->melded = 1;
    NSMutableArray<NSString *> *owners = [NSMutableArray array];
    for (NSDictionary *t in tiles) {
        const int loc = [t[@"loc"] intValue];
        const BOOL j = [t[@"j"] boolValue], mine = [t[@"mine"] boolValue];
        const int c = [t[@"c"] intValue], n = [t[@"n"] intValue];
        if (loc != 1 && loc != 2) continue;
        if (!j && (c < 0 || c >= NCOL || n < 1 || n > NNUM)) { *why = @"타일 값 이상"; return -1; }
        RKDefHand *h = NULL;
        if (loc == 2) {
            if (j) (*bj)++; else board[c][n]++;
            continue;
        }
        if (mine) h = me;
        else {
            NSString *o = t[@"owner"];
            if (![o isKindOfClass:[NSString class]] || !o.length) { *why = @"상대 타일 주인 모름"; return -1; }
            NSUInteger k = [owners indexOfObject:o];
            if (k == NSNotFound) {
                if ((int)owners.count >= RK_DEF_MAX_OPP) { *why = @"상대가 너무 많음"; return -1; }
                k = owners.count;
                [owners addObject:o];
                memset(&opp[k], 0, sizeof opp[k]);
            }
            h = &opp[k];
        }
        if (j) h->j++; else h->r[c][n]++;
    }
    if ((int)owners.count != expectOpp) { *why = @"상대 손패를 다 못 읽음"; return -1; }
    for (int i = 0; i < (int)owners.count; i++) {
        if (rkDefCount(&opp[i], 1) == 0) { *why = @"상대 손패가 비어 있음"; return -1; }
        int fm = rkClientFirstMeld(owners[i]);
        if (fm < 0) { *why = @"상대 첫 등록 여부를 못 읽음"; return -1; }
        opp[i].melded = fm;
    }
    return (int)owners.count;
}

static NSString *rkGateMsg(int code) {
    return [NSString stringWithFormat:@"호스트에서만 동작 — %@",
            [NSString stringWithUTF8String:rkGateWhy(code)] ?: @"?"];
}

// ---- ending the turn ----
// The end-of-turn buttons are not in the recon; what is known is the move type
// enum BaseMovesData.MoveType { PlayerAction, ConfirmMove, UndoMove, PassMove, AI }
// and that a real drag ends in FireMoveMadeEvent with an RmkbMovesData. So the
// turn is ended the same way: an RmkbMovesData whose TypeOfMove is ConfirmMove
// (after placing) or PassMove (draw a tile), fired through the view. The enum
// values are read from the enum itself when possible (fallback 1 and 3).
static int rkMoveTypeValue(const char *name, int fallback) {
    void *bm = f_class_from_name(gAsmImg, "", "BaseMovesData");
    if (!bm || !f_class_get_nested_types) return fallback;
    void *iter = NULL, *nc;
    while ((nc = f_class_get_nested_types(bm, &iter))) {
        const char *nn = f_class_get_name(nc);
        if (!nn || strcmp(nn, "MoveType") != 0) continue;
        // An enum member is a static literal field; il2cpp_field_static_get_value
        // reads a literal's value from metadata (no class initialisation). Without
        // it, fall back to the declared order (value__ first, then one static per
        // member), which matches the recon's PlayerAction..AI listing.
        void *fi = NULL, *f; int idx = 0;
        while ((f = f_class_get_fields(nc, &fi))) {
            if (!(f_field_get_flags(f) & 0x10)) continue;
            const char *fn = f_field_get_name(f);
            if (fn && strcmp(fn, name) == 0) {
                int v = idx;
                if (f_field_static_get_value) f_field_static_get_value(f, &v);
                return v;
            }
            idx++;
        }
    }
    return fallback;
}

static BOOL rkFireTurnMove(const char *typeName, int fallback) {
    static size_t sType = 0, sSeat = 0; static BOOL sTried = NO;
    if (!sTried) {
        sTried = YES;
        void *bm = f_class_from_name(gAsmImg, "", "BaseMovesData");
        const RKFieldSpec fs[] = { {"TypeOfMove", &sType}, {"MoveMakingSeat", &sSeat}, {NULL, NULL} };
        int got = rkResolveFields(bm, fs);
        if (!sType) got = 0;
        if (got != 2)
            RKLOG(@"[turn] BaseMovesData TypeOfMove@0x%zx MoveMakingSeat@0x%zx (%d of 2 found)",
                  sType, sSeat, got);
    }
    if (!sType || !f_object_new || !f_class_get_method_from_name || !f_runtime_invoke) return NO;
    void *cls = f_class_from_name(gAsmImg, "", "RmkbMovesData");
    if (!cls) return NO;
    void *md = f_object_new(cls);
    if (!md) return NO;
    void *ctor = f_class_get_method_from_name(cls, ".ctor", 0);
    if (ctor) { void *exc = NULL; f_runtime_invoke(ctor, md, NULL, &exc); if (exc) return NO; }
    int type = rkMoveTypeValue(typeName, fallback);
    *(int *)((char *)md + sType) = type;
    BOOL ok = rkApplyMove(md);
    if (!ok) RKLOG(@"[turn] %s not fired (TypeOfMove=%d)", typeName, type);
    return ok;
}

// ================= On-screen overlay (button + result panel) =================
// A dedicated top-level window that passes touches through EXCEPT on its own
// controls, so the game keeps working while our button/panel stay visible+tappable.
// A transparent view that draws highlight rings on the tiles to play
// connecting each recommended set. Non-interactive (touches pass through).
@interface RKDrawView : UIView
@property (nonatomic, strong) NSArray *highlights;  // dicts {p:NSValue}
@property (nonatomic) CGFloat pitch;                 // rack tile spacing, 0 unknown
@end
@implementation RKDrawView
// Rings sized from the rack's own tile spacing so neighbouring rings never touch
// (they used to be a fixed 44x52 with a 4 pt line, which on a tight rack ran into
// each other). A thin bright line over a dark halo reads on light tiles and the
// dark table alike, and the lime green is not one of the tile colours.
- (void)drawRect:(CGRect)r {
    CGFloat w = self.pitch > 0 ? self.pitch - 6 : 36;
    w = MAX(20, MIN(w, 48));
    CGFloat h = w * 1.3, rad = MIN(6, w * 0.18);
    UIColor *halo = [[UIColor blackColor] colorWithAlphaComponent:0.55];
    UIColor *line = [UIColor colorWithRed:0.30 green:0.95 blue:0.35 alpha:1.0];
    for (NSDictionary *hl in self.highlights) {
        CGPoint p = [hl[@"p"] CGPointValue];
        CGRect ring = CGRectMake(p.x - w / 2, p.y - h / 2, w, h);
        UIBezierPath *bp = [UIBezierPath bezierPathWithRoundedRect:ring cornerRadius:rad];
        [halo setStroke]; [bp setLineWidth:4.0]; [bp stroke];
        [line setStroke]; [bp setLineWidth:2.0]; [bp stroke];
    }
}
@end

@interface RKPassWindow : UIWindow @end
@implementation RKPassWindow
- (UIView *)hitTest:(CGPoint)pt withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:pt withEvent:e];
    if (v == self || v == self.rootViewController.view) return nil;  // empty area -> game
    return v;                                                        // our controls
}
@end

@interface RKOverlay : NSObject
+ (void)ensure;
@end

static UIWindow *gWin = nil;
static RKDrawView *gDraw = nil;
static UILabel *gToast = nil;
static UIButton *gBtn = nil;          // 손패 보기 (now hidden, toggled from AUTO settings)
static NSTimer *gRefreshTimer = nil;
static UIButton *gWinBtn = nil;       // Instant Win button (rig + auto play)
static UIButton *gAutoBtn = nil;
static UIButton *gShowHandBtn = nil;  // 손패 보기 체크박스 in AUTO settings
static NSTimer *gAutoTimer = nil;   // paces auto-place: one move per tick
// AUTO mode: while on, each of my turns is played (or drawn) by itself.
static BOOL gTurnMode = NO;
static NSTimer *gTurnTimer = nil;    // polls whose turn it is
static RKTurn gTurn;                 // see RK_TURN_CORE
static int gTurnLastMine = -2;       // last rkMyTurn value (for logging/toasts)
static void *gTurnLastView = NULL;   // detects a new match so gTurn resets cleanly
static int gTurnEndKind = 0;         // 1 confirm, 2 draw: what ended (or is ending) the turn
static int gTurnRackAtEnd = -1;      // my rack size when that move went out (-1 unknown)
static const NSTimeInterval kTurnPoll = 0.5;
static double gTurnStartedAt = 0;    // when AUTO was switched on
static const NSTimeInterval kTurnEndTimeout = 4.0;

// Seconds per placed tile — hold the AUTO button to change it.
//
// This is a hand reaching across a board, not a script: below about half a
// second the tiles snap into place faster than anyone could drag them. The
// timer itself runs at a fixed poll and acts only once the interval has
// elapsed, so a run in flight picks up a new setting on its next tile instead
// of having to be restarted.
static const NSTimeInterval kAutoPoll = 0.05;
static const NSTimeInterval kAutoTickMin = 0.1, kAutoTickMax = 1.0;
static NSString * const kAutoTickKey = @"RKAutoTick";
static NSTimeInterval gAutoTick = 0.6;
static UIView *gSpeedPanel = nil;
static UILabel *gSpeedLabel = nil;
static BOOL gShowHand = NO;           // 손패 보기 (체크박스 on/off)
static NSString * const kShowHandKey = @"rk_show_hand";
static BOOL gWinMode = NO;            // Instant Win mode active
static NSTimer *gWinTimer = nil;

// ================= Deck rig: rewrite my hand to a perfect 14-tile set =================
static BOOL gRigDeck = NO;
static NSString * const kDrawEndKey = @"rk_ai_draw_end";   // 1 = front, 2 = back (learnt)
// AUTO block + shed (RK_DEFEND_CORE): off unless ticked; runs only on the host.
static BOOL gDefend = NO;
static NSString * const kDefendKey = @"rk_defend";
static UIButton *gDefendBtn = nil;     // its checkbox in AUTO's settings panel
static UILabel *gDefendNoteLabel = nil; // under it: whether it can run here, and why not
static int gDefendExpect = 0;           // rack tiles the chosen block/shed play puts down
static NSString *gDefendMsg = nil;      // its toast
static NSTimer *gPanelTimer = nil;   // refreshes that line while the panel is open

static BOOL rkWriteCardValue(void *card, int color, int num0, bool joker) {
    if (!card || !OFF.cvResolved) return NO;
    char *base;
    if (OFF.cvEmbedded) {
        base = (char *)card + OFF.card_Value - 0x10;
    } else {
        base = *(char **)((char *)card + OFF.card_Value);
        if (!base) return NO;
    }
    *(int *)(base + OFF.cv_Color) = color;
    *(int *)(base + OFF.cv_NumericValue) = num0;
    *(unsigned char *)(base + OFF.cv_IsJoker) = joker ? 1 : 0;
    return YES;
}

// Why the rig did not work. The first version wrote new colours/numbers into the
// Card objects the 3D view shows. Those are copies: the game's own state is the
// master copy (BaseMasterClient._gameData), where a card is its CardID and its
// value follows from the ID (CardValFromID); updates carry IDs only. The next
// update from the master (any move, a draw, the turn passing) rebuilt the view
// with the real values, and AUTO's moves, planned on the fake values, were
// checked by card ID against the real ones and refused or reduced to attaching.
// Taking over as Photon master and forcing CurrentSeat only touched copies too,
// and in an online room would have affected other players, so both are gone.
//
// Now, on the host only (rkHostGate(YES) -> rkRigGateDecide: this device holds the
// offline or alone in a closed room, this device holding the master copy, a match
// that does not count toward scores), on each of my turns: if my rack can already
// go out this turn (rk_solve_ex with the board, or my rack alone with 30+ points
// before my first meld), nothing changes. Otherwise the plan (rkRigPlanN) picks as
// many tiles as my rack holds from my rack and the draw stack, keeping as many of
// my rack tiles as it can; for each rack card that is not in the plan, that card and a
// stack card holding a missing plan tile exchange identities (CardID and value),
// in the master copy, with CardsByCardIDs (and Cards[], when it is indexed by ID)
// kept in step. Nothing moves between lists, so the stack and every hand keep
// their sizes. The master copy is then published the game's own way
// (MultiplayerMasterRef.UpdateGameDataInRoom), which offline goes nowhere but this
// device's own view. If any step fails, the swaps done so far are undone.
// 1 = this is the game's last round, 0 = not (or unknown). *why: what said so.
// Read from my RmkbGameClient.IsFinalRound (the flag the game shows its "final
// round" banner from), or the draw stack (RmkbGameData.StackCards) being empty,
// since no tile can be drawn then and only placing lowers my rack's points.
static int rkFinalRound(const char **why) {
    *why = "no";
    static size_t sFinal = 0, sStack = 0; static BOOL sTried = NO;
    if (!sTried) {
        sTried = YES;
        void *cls = f_class_from_name(gAsmImg, "", "RmkbGameClient");
        const RKFieldSpec fs[] = { {"IsFinalRound", &sFinal}, {NULL, NULL} };
        if (rkResolveFields(cls, fs) != 1) sFinal = 0;
        void *gcls = f_class_from_name(gAsmImg, "", "RmkbGameData");
        if (gcls) rkFieldInfo(gcls, "StackCards", &sStack, NULL);
        RKLOG(@"[turn] IsFinalRound@0x%zx StackCards@0x%zx", sFinal, sStack);
    }
    void *me = sFinal ? rkMyClient() : NULL;
    if (me && *(bool *)((char *)me + sFinal)) { *why = "IsFinalRound"; return 1; }
    void *gd = sStack ? rkGameData() : NULL;
    void **items = NULL; int n = -1;
    if (gd && rkListItems(*(void **)((char *)gd + sStack), &items, &n) && n == 0) {
        *why = "stack empty"; return 1;
    }
    return 0;
}

// Host guard: returns YES when this device is the Photon master AND holds the
// live RmkbMasterClient with the game's master data.
static BOOL rkIsHost(void **mgdOut) {
    *mgdOut = NULL;
    if (rkPhotonFlag("get_IsMasterClient") != 1) return NO;
    void *mgd = NULL;
    if (!rkMasterClient(&mgd) || !mgd) return NO;
    *mgdOut = mgd;
    return YES;
}

// Attempt to become the Photon MasterClient via PhotonNetwork.SetMasterClient.
// Returns 1 on success, 0 on failure, -1 if unreadable.
static int rkTakeMaster(void) {
    void *net = rkPhotonNetwork();
    if (!net) { RKLOG(@"[master] PhotonNetwork not found"); return -1; }
    // Already master?
    if (rkPhotonFlag("get_IsMasterClient") == 1) return 1;
    // Get local player
    BOOL ok = NO;
    void *localPlayer = rkInvoke0(NULL, net, "get_LocalPlayer", &ok);
    if (!ok || !localPlayer) { RKLOG(@"[master] get_LocalPlayer failed"); return -1; }
    // Call SetMasterClient(Player)
    void *m = NULL;
    for (void *k = net; k && !m; k = rkParent(k))
        m = f_class_get_method_from_name ? f_class_get_method_from_name(k, "SetMasterClient", 1) : NULL;
    if (!m) { RKLOG(@"[master] SetMasterClient not found"); return -1; }
    void *exc = NULL;
    void *args[1] = { localPlayer };
    void *ret = f_runtime_invoke(m, NULL, args, &exc);
    if (exc) { RKLOG(@"[master] SetMasterClient exception"); return 0; }
    BOOL result = ret ? *(bool *)((char *)ret + 0x10) : NO;
    RKLOG(@"[master] SetMasterClient -> %s", result ? "true" : "false");
    return result ? 1 : 0;
}

static double gRigSyncUntil = 0;     // AUTO waits for the view until then
static int gRigIDs[RK_RIG_MAX], gRigNIDs = 0; // my rack's card IDs after the rig
static BOOL gRigTurnDone = NO;      // this turn of mine is rigged (or needed nothing)
static double gRigLastTry = -1e9;
static NSString *gRigNote = nil;     // last outcome, for the toast

static void *rkMethodN(void *obj, const char *name, int argc) {
    for (void *k = obj ? f_object_get_class(obj) : NULL; k; k = rkParent(k)) {
        void *m = f_class_get_method_from_name(k, name, argc);
        if (m) return m;
    }
    return NULL;
}

// Find the live BaseMultiplayerMaster (or RmkbMultiplayerMaster) instance.
static void *rkMultiMaster(void) {
    void *cls = f_class_from_name(gAsmImg, "InfrMultiplayer", "RmkbMultiplayerMaster");
    if (!cls) cls = f_class_from_name(gAsmImg, "InfrMultiplayer", "BaseMultiplayerMaster");
    if (!cls) return NULL;
    size_t n = 0;
    void **objs = rkLiveObjects(cls, &n);
    for (size_t i = 0; objs && i < n; i++) if (objs[i]) return objs[i];
    return NULL;
}

static BOOL rkForceDataOnServer(void *mm, void *gd) {
    if (!mm || !gd) return NO;
    void *m = rkMethodN(mm, "ForceMyGameDataOnServer", 1);
    if (!m) {
        m = rkMethodN(mm, "ForceMyGameDataOnServer", 0);
        if (m) {
            void *exc = NULL;
            f_runtime_invoke(m, mm, NULL, &exc);
            RKLOG(@"[rig] ForceMyGameDataOnServer(0) -> %s", exc ? "FAIL" : "ok");
            return exc == NULL;
        }
        RKLOG(@"[rig] ForceMyGameDataOnServer not found");
        return NO;
    }
    void *args[1] = { gd }; void *exc = NULL;
    f_runtime_invoke(m, mm, args, &exc);
    RKLOG(@"[rig] ForceMyGameDataOnServer(1) -> %s", exc ? "FAIL" : "ok");
    return exc == NULL;
}

static BOOL rkDictSet(void *dict, int key, void *val) {
    void *m = rkMethodN(dict, "set_Item", 2);
    if (!m) return NO;
    void *args[2] = { &key, val }; void *exc = NULL;
    f_runtime_invoke(m, dict, args, &exc);
    return exc == NULL;
}

static void rkCardSwapIdentity(void *a, void *b) {
    int ia = *(int *)((char *)a + OFF.card_CardID), ib = *(int *)((char *)b + OFF.card_CardID);
    int ca = 0, na = 0, cb = 0, nb = 0; bool ja = false, jb = false;
    rkReadCardValue(a, &ca, &na, &ja);
    rkReadCardValue(b, &cb, &nb, &jb);
    *(int *)((char *)a + OFF.card_CardID) = ib;
    *(int *)((char *)b + OFF.card_CardID) = ia;
    rkWriteCardValue(a, cb, nb, jb);
    rkWriteCardValue(b, ca, na, ja);
}

// One attempt. Returns the swaps made (0: my rack can already go out, so it is left
// as it is), or -1 when nothing was changed for a reason in gRigNote.
static int rkRigMaster(void) {
    gRigNote = nil;
    if (!ensureImages() || !OFF.resolved || !OFF.cvResolved || !gMyID.length) {
        gRigNote = @"타일 정보를 아직 못 읽음"; return -1;
    }
    // Try host path first; fall back to non-host (local data + ForceMyGameDataOnServer).
    void *mgd = NULL;
    void *mc = NULL;
    BOOL isHost = rkIsHost(&mgd);
    if (isHost) mc = rkMasterClient(&mgd);
    if (!mgd) {
        mgd = rkGameData();
    }
    if (!mgd) { gRigNote = @"게임 데이터를 못 찾음"; return -1; }
    void *viewGD = rkGameData();
    RKLOG(@"[rig] isHost=%d mgd=%p mc=%p viewGD=%p same=%d",
          isHost, mgd, mc, viewGD, mgd == viewGD);

    static size_t oByID = 0, oBoard = 0, oStack = 0, oByPlayer = 0, oCards = 0, oMM = 0;
    static BOOL sRes = NO;
    if (!sRes) {
        sRes = YES;
        void *cls = f_object_get_class(mgd);
        rkFieldInfo(cls, "CardsByCardIDs", &oByID, NULL);
        rkFieldInfo(cls, "BoardCards", &oBoard, NULL);
        rkFieldInfo(cls, "StackCards", &oStack, NULL);
        rkFieldInfo(cls, "CardsByPlayerID", &oByPlayer, NULL);
        rkFieldInfo(cls, "Cards", &oCards, NULL);
        RKLOG(@"[rig] ByID@0x%zx Board@0x%zx Stack@0x%zx ByPlayer@0x%zx Cards@0x%zx",
              oByID, oBoard, oStack, oByPlayer, oCards);
    }
    // oMM resolved separately: mc may appear later (non-host first, host next game)
    if (!oMM && mc) {
        rkFieldInfo(f_object_get_class(mc), "MultiplayerMasterRef", &oMM, NULL);
        RKLOG(@"[rig] MM@0x%zx (resolved)", oMM);
    }
    if (!oByID || !oBoard || !oStack || !oByPlayer) { gRigNote = @"게임 데이터 구조가 다름"; return -1; }
    void **board = NULL, **stack = NULL, **rack = NULL; int nBoard = 0, nStack = 0, nRack = 0;
    if (!rkListItems(*(void **)((char *)mgd + oBoard), &board, &nBoard) ||
        !rkListItems(*(void **)((char *)mgd + oStack), &stack, &nStack)) {
        gRigNote = @"보드/더미를 못 읽음"; return -1;
    }
    void *myKey = f_string_new ? f_string_new(gMyID.UTF8String) : NULL;
    void *myList = myKey ? rkInvoke1(*(void **)((char *)mgd + oByPlayer), "get_Item", myKey) : NULL;
    if (!rkListItems(myList, &rack, &nRack) || nRack < 1 || nRack > RK_RIG_MAX ||
        nStack < 0 || nStack > 256) {
        gRigNote = @"내 손패를 못 읽음"; return -1;
    }

    static int rk[RK_RIG_MAX][3], st[256][3];
    int avail[NCOL][NNUM + 1], rackCnt[NCOL][NNUM + 1], boardCnt[NCOL][NNUM + 1];
    int rackJ = 0, boardJ = 0;
    memset(avail, 0, sizeof avail); memset(rackCnt, 0, sizeof rackCnt); memset(boardCnt, 0, sizeof boardCnt);
    for (int i = 0; i < nBoard; i++) {
        int c = 0, n0 = 0; bool j = false;
        if (!board[i] || !rkReadCardValue(board[i], &c, &n0, &j)) { gRigNote = @"카드 값을 못 읽음"; return -1; }
        if (j) boardJ++;
        else if (c >= 0 && c < NCOL && n0 >= 0 && n0 < NNUM) boardCnt[c][n0 + 1]++;
    }
    for (int i = 0; i < nRack; i++) {
        int c = 0, n0 = 0; bool j = false;
        if (!rack[i] || !rkReadCardValue(rack[i], &c, &n0, &j)) { gRigNote = @"카드 값을 못 읽음"; return -1; }
        rk[i][0] = c; rk[i][1] = n0 + 1; rk[i][2] = j;
        if (j) rackJ++;
        else if (c >= 0 && c < NCOL && n0 >= 0 && n0 < NNUM) { avail[c][n0 + 1]++; rackCnt[c][n0 + 1]++; }
    }
    // Already a winning rack: leave it. Before my first meld (or unknown) my rack
    // must go down alone with 30+ points; after it, with the board's help.
    const int fm = rkFirstMeldPending();
    const BOOL pending = fm != 0;
    {
        static RKResult res;
        int zero[NCOL][NNUM + 1]; memset(zero, 0, sizeof zero);
        int rc[NCOL][NNUM + 1]; memcpy(rc, rackCnt, sizeof rc);
        if (pending) rk_solve_ex(zero, rc, 0, rackJ, &res);
        else         rk_solve_ex(boardCnt, rc, boardJ, rackJ, &res);
        const int put = rkRackTilesPlaced(&res, pending ? 0 : boardJ);
        if (put == nRack && (!pending || rkResultPoints(&res) >= RK_MIN_FIRST_MELD)) {
            gRigNote = @"이미 이번 차례에 다 낼 수 있음 — 그대로 둠";
            RKLOG(@"[rig] rack of %d can go out as it is (firstMeld=%d), left alone", nRack, fm);
            return 0;
        }
    }
    int stackJ = 0;
    for (int i = 0; i < nStack; i++) {
        int c = 0, n0 = 0; bool j = false;
        if (!stack[i] || !rkReadCardValue(stack[i], &c, &n0, &j)) { gRigNote = @"카드 값을 못 읽음"; return -1; }
        st[i][0] = c; st[i][1] = n0 + 1; st[i][2] = j;
        if (j) stackJ++;
        else if (c >= 0 && c < NCOL && n0 >= 0 && n0 < NNUM) avail[c][n0 + 1]++;
    }
    // Tiles on other players' racks: every card (Cards[]) minus board, stack and
    // mine. Only used to prefer numbers nobody else holds; unread = none held.
    int opp[NCOL][NNUM + 1]; memset(opp, 0, sizeof opp);
    {
        void **all = NULL; int nAll = 0;
        if (oCards && rkListItems(*(void **)((char *)mgd + oCards), &all, &nAll) && nAll > 0) {
            for (int i = 0; i < nAll; i++) {
                int c = 0, n0 = 0; bool j = false;
                if (all[i] && rkReadCardValue(all[i], &c, &n0, &j) && !j &&
                    c >= 0 && c < NCOL && n0 >= 0 && n0 < NNUM) opp[c][n0 + 1]++;
            }
            for (int c = 0; c < NCOL; c++) for (int v = 1; v <= NNUM; v++) {
                opp[c][v] -= avail[c][v] + boardCnt[c][v];
                if (opp[c][v] < 0) opp[c][v] = 0;
            }
        }
    }
    // Jokers: only the ones already mine or still in the stack (never another
    // player's or one on the board), two at most; fewer when no hand fits them.
    static int plan[RK_RIG_MAX][2], keep[RK_RIG_MAX], give[RK_RIG_MAX], take[RK_RIG_MAX];
    int jWant = rackJ + stackJ; if (jWant > RK_RIG_JMAX) jWant = RK_RIG_JMAX;
    unsigned seed = (unsigned)(CFAbsoluteTimeGetCurrent() * 1000.0) | 1u;
    int pts = 0, jUsed = jWant;
    for (; jUsed >= 0 && !pts; jUsed--)
        pts = rkRigPlanN(avail, rackCnt, opp, jUsed, nRack, pending ? RK_MIN_FIRST_MELD : 0, seed, plan);
    jUsed++;
    int nSwap = pts ? rkRigMatch((const int (*)[3])rk, nRack, (const int (*)[3])st, nStack,
                                 (const int (*)[2])plan, keep, give, take) : -1;
    if (nSwap < 0) {
        gRigNote = nRack < 3 ? @"손패가 3장 미만 — 바꿀 조합 없음" : @"더미로 만들 수 있는 손패 조합이 없음";
        return -1;
    }

    void *byID = *(void **)((char *)mgd + oByID);
    void **cardsArr = NULL; int nCards = 0;
    if (oCards) rkListItems(*(void **)((char *)mgd + oCards), &cardsArr, &nCards);
    int done = 0; BOOL ok = YES;
    for (; done < nSwap && ok; done++) {
        void *a = rack[give[done]], *b = stack[take[done]];
        int ia = *(int *)((char *)a + OFF.card_CardID), ib = *(int *)((char *)b + OFF.card_CardID);
        rkCardSwapIdentity(a, b);
        ok = rkDictSet(byID, ib, a) && rkDictSet(byID, ia, b);
        if (ok && cardsArr && ia >= 0 && ib >= 0 && ia < nCards && ib < nCards &&
            cardsArr[ia] == a && cardsArr[ib] == b) {
            cardsArr[ia] = b; cardsArr[ib] = a;                // Cards[] indexed by ID
        }
    }
    if (ok && nSwap > 0) {
        if (isHost && mc && oMM) {
            // Host path: UpdateGameDataInRoom via the master's MultiplayerMasterRef
            void *mm = *(void **)((char *)mc + oMM);
            ok = mm && rkMethodN(mm, "UpdateGameDataInRoom", 1);
            if (ok) {
                void *args[1] = { mgd }; void *exc = NULL;
                f_runtime_invoke(rkMethodN(mm, "UpdateGameDataInRoom", 1), mm, args, &exc);
                ok = exc == NULL;
            }
            RKLOG(@"[rig] host publish via UpdateGameDataInRoom -> %s", ok ? "ok" : "FAIL");
        } else {
            // Non-host path: push modified local data via ForceMyGameDataOnServer
            void *mm = rkMultiMaster();
            if (mm) {
                ok = rkForceDataOnServer(mm, mgd);
            } else {
                RKLOG(@"[rig] no MultiplayerMaster instance found, trying SetCustomProperties");
                ok = NO;
            }
            RKLOG(@"[rig] non-host publish via ForceMyGameDataOnServer -> %s", ok ? "ok" : "FAIL");
        }
    }
    if (!ok) {
        // undo in reverse: identities, dictionary, Cards[]
        for (int k = done - 1; k >= 0; k--) {
            void *a = rack[give[k]], *b = stack[take[k]];
            rkCardSwapIdentity(a, b);
            int ia = *(int *)((char *)a + OFF.card_CardID), ib = *(int *)((char *)b + OFF.card_CardID);
            rkDictSet(byID, ia, a); rkDictSet(byID, ib, b);
            if (cardsArr && ia >= 0 && ib >= 0 && ia < nCards && ib < nCards &&
                cardsArr[ia] == b && cardsArr[ib] == a) { cardsArr[ia] = a; cardsArr[ib] = b; }
        }
        RKLOG(@"[rig] failed after %d/%d swaps, undone", done, nSwap);
        gRigNote = @"적용 중 실패 — 원래대로 되돌림";
        return -1;
    }
    // If the view game data is a separate object, mirror the swaps there too.
    // Without this, the master copy has rigged values but the view still shows
    // the originals, so the solver reads old values and tiles look unchanged.
    if (ok && nSwap > 0 && viewGD && viewGD != mgd && oByID && oByPlayer && oStack) {
        void *vByID = *(void **)((char *)viewGD + oByID);
        void *vStack = *(void **)((char *)viewGD + oStack);
        void *vMyKey = f_string_new ? f_string_new(gMyID.UTF8String) : NULL;
        void *vMyList = vMyKey ? rkInvoke1(*(void **)((char *)viewGD + oByPlayer), "get_Item", vMyKey) : NULL;
        void **vRack = NULL, **vSt = NULL; int vnRack = 0, vnStack = 0;
        BOOL vOK = rkListItems(vMyList, &vRack, &vnRack) && rkListItems(vStack, &vSt, &vnStack);
        int vDone = 0;
        if (vOK && vnRack == nRack && vnStack == nStack) {
            void **vCardsArr = NULL; int vnCards = 0;
            if (oCards) rkListItems(*(void **)((char *)viewGD + oCards), &vCardsArr, &vnCards);
            for (int i = 0; i < nSwap; i++) {
                void *a = vRack[give[i]], *b = vSt[take[i]];
                if (!a || !b) continue;
                int ia = *(int *)((char *)a + OFF.card_CardID), ib = *(int *)((char *)b + OFF.card_CardID);
                int wantID = *(int *)((char *)rack[give[i]] + OFF.card_CardID);
                if (ia == wantID) continue;                    // already synced by UpdateGameDataInRoom
                rkCardSwapIdentity(a, b);
                if (vByID) { rkDictSet(vByID, ib, a); rkDictSet(vByID, ia, b); }
                if (vCardsArr && ia >= 0 && ib >= 0 && ia < vnCards && ib < vnCards &&
                    vCardsArr[ia] == a && vCardsArr[ib] == b) {
                    vCardsArr[ia] = b; vCardsArr[ib] = a;
                }
                vDone++;
            }
        }
        RKLOG(@"[rig] view mirror: viewGD=%p vRack=%d vStack=%d swapped=%d/%d",
              viewGD, vnRack, vnStack, vDone, nSwap);
    }

    gRigNIDs = 0;
    for (int i = 0; i < nRack && i < RK_RIG_MAX; i++) gRigIDs[gRigNIDs++] = *(int *)((char *)rack[i] + OFF.card_CardID);
    gRigSyncUntil = CFAbsoluteTimeGetCurrent() + 8.0;
    RKLOG(@"[rig] rack %d tiles: planned hand %d points, %d jokers (firstMeld=%d), %d swaps with the stack, published",
          nRack, pts, jUsed, fm, nSwap);
    gRigNote = [NSString stringWithFormat:@"🃏 덱 조작 완료 (%d장 중 %d장 교체, %d점)", nRack, nSwap, pts];
    return nSwap;
}

// Try the rig on my turn (at most every 2 s until it works or finds nothing to
// change; turnTick clears gRigTurnDone when the turn passes). Returns the swaps
// made this call, 0 when nothing changed.
static int rkRigMaybe(void) {
    if (!gRigDeck || gRigTurnDone) return 0;
    double now = CFAbsoluteTimeGetCurrent();
    if (now - gRigLastTry < 2.0) return 0;
    gRigLastTry = now;
    const int r = rkRigMaster();
    if (r >= 0) gRigTurnDone = YES;
    if (r > 0) gRigApplied = YES;
    if (r < 0) RKLOG(@"[rig] not applied: %@", gRigNote ?: @"?");
    return r > 0 ? r : 0;
}

// 1: the view shows my rigged rack, 0: not yet, -1: no rig waiting.
static int rkRigViewSynced(NSArray *tiles) {
    if (!gRigApplied || !gRigNIDs) return -1;
    int n = 0, hit = 0;
    for (NSDictionary *t in tiles) {
        if ([t[@"loc"] intValue] != 1 || ![t[@"mine"] boolValue]) continue;
        n++;
        int id = [t[@"id"] intValue];
        for (int i = 0; i < gRigNIDs; i++) if (gRigIDs[i] == id) { hit++; break; }
    }
    if (n == gRigNIDs && hit == n) { gRigNIDs = 0; return 1; }   // synced once: stop checking
    return 0;
}

// ---- AI draw rig ----
// On the host the AI's turns run on this device: the AI's move says "take a
// card" (RmkbAIMove.IsTakeCard) and RmkbGameDataManipulator.DealCardToCurrentPlayer
// hands it a card from the master copy's StackCards, a list shuffled once at the
// start (RmkbMasterClient.ShuffleCards). So while an AI has the turn, the tiles at
// the end(s) of that list are put to the ones that help its rack least
// (rkDrawPick), by swapping list positions inside the stack: no card changes
// identity, the stack keeps its size and nobody's rack is touched. Which end the
// game deals from is not in the metadata: until a draw is seen, both ends are set;
// each draw is logged ("[draw] ... took the front|back|another tile") and the end
// it came from is remembered. Same host check as the deck rig (rkHostGate(YES)).
static int gDrawEnd = 0;             // 0 unknown, 1 front (index 0), 2 back (last)
static NSString *gDrawWatchID = nil; // the AI whose draw is being watched
static int gDrawWatchCount = -1, gDrawFrontID = -1, gDrawBackID = -1;
static double gDrawLastTry = -1e9;

static void rkDrawRigTick(void) {
    const double now = CFAbsoluteTimeGetCurrent();
    if (now - gDrawLastTry < 0.5) return;
    gDrawLastTry = now;
    if (!gDrawEnd) {
        const NSInteger e = [[NSUserDefaults standardUserDefaults] integerForKey:kDrawEndKey];
        if (e == 1 || e == 2) gDrawEnd = (int)e;
    }
    if (!ensureImages() || !OFF.resolved || !OFF.cvResolved) return;
    void *mgd = NULL;
    if (!rkIsHost(&mgd)) { gDrawWatchID = nil; return; }     // host only, see rkIsHost
    if (!gMyID.length) rkGatherTilesEx(0, 1, NO);
    if (!gMyID.length) return;
    static size_t oStack = 0, oByPlayer = 0; static BOOL sRes = NO;
    if (!sRes) {
        sRes = YES;
        void *cls = f_object_get_class(mgd);
        rkFieldInfo(cls, "StackCards", &oStack, NULL);
        rkFieldInfo(cls, "CardsByPlayerID", &oByPlayer, NULL);
    }
    if (!oStack || !oByPlayer || !f_string_new) return;
    void *byPlayer = *(void **)((char *)mgd + oByPlayer);

    // 1. a draw by the AI being watched: which end did it come from?
    if (gDrawWatchID.length) {
        void **items = NULL; int n = 0;
        void *key = f_string_new(gDrawWatchID.UTF8String);
        void *list = key ? rkInvoke1(byPlayer, "get_Item", key) : NULL;
        if (list && rkListItems(list, &items, &n)) {
            if (gDrawWatchCount >= 0 && n == gDrawWatchCount + 1) {
                int end = 0;
                for (int i = 0; i < n; i++) {
                    if (!items[i]) continue;
                    const int id = *(int *)((char *)items[i] + OFF.card_CardID);
                    if (id == gDrawFrontID) end = 1;
                    else if (id == gDrawBackID) end = 2;
                }
                RKLOG(@"[draw] AI %@ took %s (front id %d, back id %d)", gDrawWatchID,
                      end == 1 ? "the front tile" : end == 2 ? "the back tile" : "another tile",
                      gDrawFrontID, gDrawBackID);
                if (end && !gDrawEnd) {
                    gDrawEnd = end;
                    [[NSUserDefaults standardUserDefaults] setInteger:end forKey:kDrawEndKey];
                }
                gDrawWatchID = nil;
            } else {
                gDrawWatchCount = n;              // tiles played: keep watching from here
            }
        } else gDrawWatchID = nil;
    }

    // 2. an AI has the turn: put the tiles it can least use where it will draw
    NSString *cur = nil;
    void *client = rkCurrentClient(mgd, &cur);
    if (client) cur = rkClientID(client);
    if (!cur.length || [cur isEqualToString:gMyID]) return;
    void **rack = NULL, **stack = NULL; int nRack = 0, nStack = 0;
    void *key = f_string_new(cur.UTF8String);
    void *list = key ? rkInvoke1(byPlayer, "get_Item", key) : NULL;
    if (!list || !rkListItems(list, &rack, &nRack)) return;
    if (!rkListItems(*(void **)((char *)mgd + oStack), &stack, &nStack) || nStack < 1 || nStack > 256) return;
    int rc[NCOL][NNUM + 1], rj = 0; memset(rc, 0, sizeof rc);
    for (int i = 0; i < nRack; i++) {
        int c = 0, n0 = 0; bool j = false;
        if (!rack[i] || !rkReadCardValue(rack[i], &c, &n0, &j)) return;
        if (j) rj++; else if (c >= 0 && c < NCOL && n0 >= 0 && n0 < NNUM) rc[c][n0 + 1]++;
    }
    static int st[256][3];
    for (int i = 0; i < nStack; i++) {
        int c = 0, n0 = 0; bool j = false;
        if (!stack[i] || !rkReadCardValue(stack[i], &c, &n0, &j)) return;
        st[i][0] = c; st[i][1] = n0 + 1; st[i][2] = j;
    }
    int targets[2], nT = 0;
    if (gDrawEnd != 2) targets[nT++] = 0;
    if (gDrawEnd != 1 && nStack > 1) targets[nT++] = nStack - 1;
    int pick[2];
    const int nP = rkDrawPick((const int (*)[NNUM + 1])rc, rj, (const int (*)[3])st, nStack, nT, pick);
    int moved = 0;
    for (int k = 0; k < nP; k++) {
        const int t = targets[k], q = pick[k];
        const int useT = st[t][2] ? 1 << 20 : rkDrawUse((const int (*)[NNUM + 1])rc, rj, st[t][0], st[t][1]);
        const int useQ = rkDrawUse((const int (*)[NNUM + 1])rc, rj, st[q][0], st[q][1]);
        if (t == q || useT <= useQ) continue;               // already as good
        void *tmp = stack[t]; stack[t] = stack[q]; stack[q] = tmp;
        int sv[3]; memcpy(sv, st[t], sizeof sv); memcpy(st[t], st[q], sizeof sv); memcpy(st[q], sv, sizeof sv);
        for (int r = k + 1; r < nP; r++) if (pick[r] == t) pick[r] = q;   // that tile moved
        moved++;
    }
    const int frontID = *(int *)((char *)stack[0] + OFF.card_CardID);
    const int backID = *(int *)((char *)stack[nStack - 1] + OFF.card_CardID);
    if (moved || ![gDrawWatchID isEqualToString:cur] || frontID != gDrawFrontID || backID != gDrawBackID)
        RKLOG(@"[draw] AI %@ (%d tiles): next draw front %d-%d, back %d-%d, end=%d, moved %d",
              cur, nRack, st[0][0], st[0][1], st[nStack - 1][0], st[nStack - 1][1], gDrawEnd, moved);
    if (![gDrawWatchID isEqualToString:cur]) { gDrawWatchID = cur; gDrawWatchCount = nRack; }
    gDrawFrontID = frontID; gDrawBackID = backID;
}

static void rkLoadAutoTick(void) {
    double v = [[NSUserDefaults standardUserDefaults] doubleForKey:kAutoTickKey];
    if (v >= kAutoTickMin && v <= kAutoTickMax) gAutoTick = v;
    gDefend = [[NSUserDefaults standardUserDefaults] boolForKey:kDefendKey];
    gShowHand = [[NSUserDefaults standardUserDefaults] boolForKey:kShowHandKey];
}

// A floating control: tap to act, drag to move it out of the way.
static UIButton *rkMakeButton(NSString *title, UIColor *tint, CGRect frame,
                              id target, SEL action) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = frame;
    b.backgroundColor = [tint colorWithAlphaComponent:0.9];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    b.layer.cornerRadius = 8;
    b.layer.zPosition = 100000;
    [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    [b addGestureRecognizer:[[UIPanGestureRecognizer alloc]
        initWithTarget:target action:NSSelectorFromString(@"drag:")]];
    return b;
}

// Where each of my rack tiles was on screen at the last refresh, by card ID.
// A tile that moved more than a few points since then is still animating.
static NSMutableDictionary<NSNumber *, NSValue *> *gTilePrev = nil;
static BOOL rkStillTile(int cardID, CGPoint p) {
    NSValue *v = gTilePrev[@(cardID)];
    if (!v) return NO;                                    // first sighting: wait one refresh
    CGPoint q = v.CGPointValue;
    return fabs(q.x - p.x) <= 3 && fabs(q.y - p.y) <= 3;
}
static void rkStillCommit(NSArray *tiles) {
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    for (NSDictionary *t in tiles)
        if ([t[@"loc"] intValue] == 1 && [t[@"mine"] boolValue]) m[t[@"id"]] = t[@"p"];
    gTilePrev = m;
}

// TileContainer.TileObject is active in the scene (a pooled or hidden tile is not).
// Unknown counts as shown, so the overlay works where this cannot be read.
static BOOL rkTileShown(void *tc) {
    static size_t sOff = 0; static void *sActive = NULL; static BOOL sTried = NO;
    if (!sTried) {
        sTried = YES;
        void *tcC = f_class_from_name(gAsmImg, "", "TileContainer");
        void *goC = f_class_from_name(gCoreImg, "UnityEngine", "GameObject");
        if (tcC && goC && rkFieldInfo(tcC, "TileObject", &sOff, NULL))
            sActive = f_class_get_method_from_name(goC, "get_activeInHierarchy", 0);
        if (!sActive) sOff = 0;
    }
    if (!tc || !sOff) return YES;
    void *go = *(void **)((char *)tc + sOff);
    if (!go) return NO;
    void *exc = NULL;
    void *box = f_runtime_invoke(sActive, go, NULL, &exc);
    if (exc || !box) return YES;
    return *(bool *)((char *)box + 0x10) ? YES : NO;
}

// Typical distance between neighbouring tiles in my rack, in points (0 unknown):
// the median gap to the nearest tile on the same row.
static CGFloat rkRackPitch(NSArray *tiles) {
    NSMutableArray<NSValue *> *pts = [NSMutableArray array];
    for (NSDictionary *t in tiles)
        if ([t[@"loc"] intValue] == 1 && [t[@"mine"] boolValue] && [t[@"up"] boolValue]) [pts addObject:t[@"p"]];
    NSMutableArray<NSNumber *> *gaps = [NSMutableArray array];
    for (NSValue *a in pts) {
        CGPoint p = a.CGPointValue; CGFloat best = 1e9;
        for (NSValue *b in pts) {
            if (a == b) continue;
            CGPoint q = b.CGPointValue;
            if (fabs(q.y - p.y) > 12) continue;
            CGFloat d = fabs(q.x - p.x);
            if (d > 2 && d < best) best = d;
        }
        if (best < 1e9) [gaps addObject:@(best)];
    }
    if (gaps.count < 3) return 0;
    [gaps sortUsingSelector:@selector(compare:)];
    return gaps[gaps.count / 2].doubleValue;
}

@implementation RKOverlay
+ (void)toast:(NSString *)msg {
    gToast.text = msg; gToast.hidden = NO;
    [gToast.superview bringSubviewToFront:gToast];
}
// Ring the rack tiles the solver can place this turn, and nothing else.
//
// The earlier version also drew a line through every recommended set. On a real
// board that is a dozen crossing lines describing groupings you cannot act on
// directly anyway — the only thing worth knowing at a glance is which tiles in
// your hand can go out. AUTO handles the rest.
+ (void)refresh {
    BOOL ownToast = !(gTurnMode || gWinMode || gWinTimer);
    CGFloat H = gWin.bounds.size.height;
    CGFloat scale = gWin.screen.scale ?: [UIScreen mainScreen].scale;
    NSArray *tiles = rkGatherTiles(H, scale);
    if (!tiles.count) {
        gDraw.highlights = @[]; [gDraw setNeedsDisplay];
        if (ownToast) [self toast:@"타일 좌표를 못 읽음 — 매치 화면에서"];
        return;
    }
    int gate = rkHostGate(NO);
    if (gate != RK_GATE_OK) {
        gDraw.highlights = @[]; [gDraw setNeedsDisplay];
        if (ownToast) [self toast:rkGateMsg(gate)];
        return;
    }
    // Before first meld (positively known), only rack tiles may form sets (30+ pts);
    // otherwise include the board so manual play sees every usable rack tile.
    int fm = rkFirstMeldPending();
    BOOL pending = (fm == 1);
    NSArray *solveTiles = tiles;
    if (pending) {
        NSMutableArray *rackOnly = [NSMutableArray array];
        for (NSDictionary *t in tiles)
            if ([t[@"loc"] intValue] == 1 && [t[@"mine"] boolValue]) [rackOnly addObject:t];
        solveTiles = rackOnly;
    }
    // A bad read or an infeasible board rings nothing and says which it was: both
    // used to fall through to "nothing to play", which is not what is going on.
    RKResult *res = &gBridgeRes;
    RKPickTile *rec = NULL; int nRec = 0;
    RKSolveStatus solveSt = rkSolveGathered(solveTiles, NO, res, &rec, &nRec);
    if (solveSt == RK_SOLVE_NOTILES) {
        if (ownToast) [self toast:@"타일을 못 읽음 — 매치 화면에서 다시."];
        return;
    }
    if (solveSt == RK_SOLVE_BADREAD || solveSt == RK_SOLVE_INFEASIBLE) {
        gDraw.highlights = @[]; [gDraw setNeedsDisplay];
        if (ownToast) [self toast:solveSt == RK_SOLVE_BADREAD ? kRKBadReadMsg
                                                              : @"보드를 유효한 세트로 해석 못함 — 놓다 만 타일 정리 후 다시"];
        return;
    }

    // Match against MY rack only, so a tile is ringed where it sits in the hand
    // rather than wherever else that face value appears.
    BOOL shortMeld = pending && rkResultPoints(res) < RK_MIN_FIRST_MELD;
    static void *sRack = NULL; static int sRackCap = 0;
    RKPickTile *rack = (RKPickTile *)rkScratch(&sRack, &sRackCap, MAX(nRec, 1), sizeof(RKPickTile));
    int nRack = rack ? rkRackPool(rec, nRec, rack) : 0;
    static int pick[RK_MAX_PLACE];
    int nPick = shortMeld ? 0 : rkPickPlace(res, rack, nRack, pick, RK_MAX_PLACE);
    // Rings went to odd places: a tile can sit in my rack in the model (Card) while
    // its 3D object is still flying there, is hidden, or is face down mid-deal, and
    // then its position is somewhere else on screen. Ring only a tile that the view
    // also has in my rack, face up, on screen, visible, and standing still since the
    // last refresh (rkStillTile).
    CGRect bounds = CGRectInset(gWin.bounds, -4, -4);
    NSMutableArray *hi = [NSMutableArray arrayWithCapacity:(NSUInteger)nPick];
    for (int k = 0; k < nPick; k++) {
        NSDictionary *t = solveTiles[(NSUInteger)rack[pick[k]].src];
        if ([t[@"cloc"] intValue] != 1 || ![t[@"up"] boolValue]) continue;
        CGPoint p = [t[@"p"] CGPointValue];
        if (!CGRectContainsPoint(bounds, p)) continue;
        if (!rkTileShown((void *)(uintptr_t)[t[@"tc"] unsignedLongLongValue])) continue;
        if (!rkStillTile([t[@"id"] intValue], p)) continue;
        BOOL dup = NO;
        for (NSDictionary *h in hi) {
            CGPoint q = [h[@"p"] CGPointValue];
            if (fabs(q.x - p.x) < 4 && fabs(q.y - p.y) < 4) { dup = YES; break; }
        }
        if (!dup) [hi addObject:@{ @"p": [NSValue valueWithCGPoint:p] }];
    }
    gDraw.pitch = rkRackPitch(tiles);
    rkStillCommit(tiles);

    gDraw.highlights = hi; gDraw.hidden = NO; [gDraw setNeedsDisplay];
    if (ownToast) {
        [self toast:shortMeld ? @"첫 등록 30점 부족"
                              : (hi.count ? [NSString stringWithFormat:@"낼 수 있는 타일 %lu장", (unsigned long)hi.count]
                                          : @"지금 낼 수 있는 타일 없음")];
    }
    [gDraw.superview bringSubviewToFront:gDraw];
    [gToast.superview bringSubviewToFront:gToast];
}

// Toggle the hand overlay. While on, it re-solves twice a second so the rings
// follow the hand and board as they change.
+ (void)toggle {
    if (gRefreshTimer) {
        [gRefreshTimer invalidate]; gRefreshTimer = nil;
        gDraw.hidden = YES; gToast.hidden = YES;
        [self styleToggle:NO];
        return;
    }
    [self styleToggle:YES];
    [self refresh];
    gRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t){
        [RKOverlay refresh];
    }];
}

+ (void)styleToggle:(BOOL)on {
    gBtn.backgroundColor = on ? [[UIColor systemBlueColor] colorWithAlphaComponent:0.95]
                              : [[UIColor systemGreenColor] colorWithAlphaComponent:0.9];
    [gBtn setTitle:on ? @"👁 ON" : @"👁 손패" forState:UIControlStateNormal];
}

+ (void)syncHandState {
    if (gShowHand && !gRefreshTimer) [self toggle];
    else if (!gShowHand && gRefreshTimer) [self toggle];
}

+ (void)toggleShowHand {
    gShowHand = !gShowHand;
    [[NSUserDefaults standardUserDefaults] setBool:gShowHand forKey:kShowHandKey];
    [self syncShowHandBtn];
    [self syncHandState];
}

+ (void)syncShowHandBtn {
    if (!gShowHandBtn) return;
    [gShowHandBtn setTitle:gShowHand ? @"☑ 손패 보기" : @"☐ 손패 보기"
                  forState:UIControlStateNormal];
}

// Instant Win: one-shot action. Take host if needed -> rig deck -> place all tiles -> confirm -> stop.
// Never stays on past a single turn. Tapping again while waiting or running cancels cleanly.
static double gWinStartedAt = 0;
static double gWinHostWaitStart = 0;
static double gWinLastTake = -1e9;

+ (void)giveUpOrStopWin:(NSString *)msg {
    if (gWinMode) {
        [self stopWinMode:msg];
    } else {
        rkTurnGiveUp(&gTurn);
        if (msg) [self toast:msg];
    }
}

+ (void)winTap {
    if (gWinTimer || gWinMode) { [self stopWinMode:@"⚡ WIN 취소"]; return; }
    ensureHooksMainThread();
    // Stop pure AUTO cleanly if it was running.
    if (gTurnMode) [self stopTurnMode:nil];

    double now = CFAbsoluteTimeGetCurrent();
    gWinStartedAt = now;
    gWinHostWaitStart = 0;
    void *mgd = NULL;
    if (!rkIsHost(&mgd)) {
        rkTakeMaster();
        gWinLastTake = now;
    }
    [self styleWin:YES];
    if ([self winExecute]) return;
    gWinTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        if ([RKOverlay winExecute]) return;
        if (CFAbsoluteTimeGetCurrent() - gWinStartedAt > 120.0)
            [RKOverlay stopWinMode:@"⚡ WIN 시간 초과"];
    }];
}

// Execute the win sequence. Returns YES if it started placement or failed conclusively;
// NO to keep polling (waiting for my turn or waiting for SetMasterClient to propagate).
+ (BOOL)winExecute {
    rkGatherTilesEx(0, 1, NO);
    int mine = rkMyTurn();
    if (mine != 1) {
        [self toast:@"⚡ 내 차례를 기다리는 중…"];
        return NO;
    }
    double now = CFAbsoluteTimeGetCurrent();
    void *mgd = NULL;
    if (!rkIsHost(&mgd)) {
        if (gWinHostWaitStart == 0) gWinHostWaitStart = now;
        if (now - gWinLastTake >= 2.0 && rkPhotonFlag("get_IsMasterClient") != 1) {
            gWinLastTake = now;
            rkTakeMaster();
        }
        if (now - gWinHostWaitStart < 8.0) {
            [self toast:@"⚡ 호스트 전환 대기 중…"];
            return NO;
        }
        [self stopWinMode:@"⚡ 호스트 전환 실패"];
        return YES;
    }
    // 1. Rig the deck once on the authoritative master copy (+ mirror to view).
    gRigDeck = YES;
    gRigApplied = NO;
    gRigTurnDone = NO;
    int r = rkRigMaster();
    if (r < 0) {
        [self stopWinMode:[NSString stringWithFormat:@"⚡ 덱 조작 실패: %@", gRigNote ?: @"?"]];
        return YES;
    }
    gRigTurnDone = YES;
    if (r > 0) {
        gRigApplied = YES;
        [self toast:@"⚡ 덱 조작 완료 — 배치 중…"];
    } else {
        [self toast:@"⚡ 이미 전부 낼 수 있음 — 배치 중…"];
    }
    // 2. Run one-shot placement + confirm, then auto-stop regardless of outcome.
    [gWinTimer invalidate]; gWinTimer = nil;
    gWinMode = YES;
    gTurnMode = YES;
    gTurnStartedAt = now;
    memset(&gTurn, 0, sizeof(gTurn));
    gTurn.seen = RK_TURN_SETTLE - 1;       // already confirmed my turn; decide right away
    gTurnLastMine = 1;
    gTurnLastView = gView;
    [gTurnTimer invalidate];
    gTurnTimer = [NSTimer scheduledTimerWithTimeInterval:kTurnPoll repeats:YES block:^(NSTimer *t) {
        [RKOverlay turnTick];
    }];
    [self turnTick];
    return YES;
}

+ (void)stopWinMode:(NSString *)why {
    [gWinTimer invalidate]; gWinTimer = nil;
    gWinMode = NO;
    gRigDeck = NO;
    gRigApplied = NO;
    gRigTurnDone = NO;
    gRigNIDs = 0;
    gWinHostWaitStart = 0;
    [self stopTurnMode:why];
    [self styleWin:NO];
}

+ (void)styleWin:(BOOL)on {
    gWinBtn.backgroundColor = on ? [[UIColor systemRedColor] colorWithAlphaComponent:0.95]
                                 : [[UIColor systemPurpleColor] colorWithAlphaComponent:0.9];
    [gWinBtn setTitle:on ? @"⏹ WIN" : @"⚡ WIN" forState:UIControlStateNormal];
}

/* Hold AUTO for its settings: speed per tile, hand view, block + shed. */
+ (void)holdAuto:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    if (gSpeedPanel) { [self hideSpeedPanel]; return; }

    UIView *root = gWin.rootViewController.view;
    CGFloat w = 248, h = 178;
    CGRect b = root.bounds;
    CGFloat x = MIN(MAX(12, gAutoBtn.center.x - w / 2), b.size.width - w - 12);
    CGFloat y = MIN(gAutoBtn.frame.origin.y + gAutoBtn.frame.size.height + 8,
                    b.size.height - h - 12);

    UIView *p = [[UIView alloc] initWithFrame:CGRectMake(x, y, w, h)];
    p.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.85];
    p.layer.cornerRadius = 12;
    p.layer.zPosition = 100003;

    gSpeedLabel = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, w - 24, 20)];
    gSpeedLabel.textColor = [UIColor whiteColor];
    gSpeedLabel.font = [UIFont boldSystemFontOfSize:13];
    [p addSubview:gSpeedLabel];

    UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(12, 30, w - 24, 28)];
    s.minimumValue = kAutoTickMin;
    s.maximumValue = kAutoTickMax;
    s.value = gAutoTick;
    [s addTarget:self action:@selector(speedChanged:)
        forControlEvents:UIControlEventValueChanged];
    [p addSubview:s];

    gShowHandBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    gShowHandBtn.frame = CGRectMake(12, 62, w - 24, 26);
    gShowHandBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    gShowHandBtn.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18];
    gShowHandBtn.layer.cornerRadius = 6;
    gShowHandBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    gShowHandBtn.contentEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 0);
    [gShowHandBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [gShowHandBtn addTarget:self action:@selector(toggleShowHand)
        forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:gShowHandBtn];

    gDefendBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    gDefendBtn.frame = CGRectMake(12, 94, w - 24, 26);
    gDefendBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    gDefendBtn.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18];
    gDefendBtn.layer.cornerRadius = 6;
    gDefendBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    gDefendBtn.contentEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 0);
    [gDefendBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [gDefendBtn addTarget:self action:@selector(toggleDefend)
        forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:gDefendBtn];

    gDefendNoteLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 122, w - 32, 22)];
    gDefendNoteLabel.font = [UIFont systemFontOfSize:11];
    gDefendNoteLabel.numberOfLines = 2;
    gDefendNoteLabel.adjustsFontSizeToFitWidth = YES;
    gDefendNoteLabel.minimumScaleFactor = 0.8;
    [p addSubview:gDefendNoteLabel];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(w - 74, h - 32, 62, 26);
    [close setTitle:@"닫기" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    close.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18];
    close.layer.cornerRadius = 6;
    [close addTarget:self action:@selector(hideSpeedPanel)
    forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:close];

    [root addSubview:p];
    gSpeedPanel = p;
    [self syncSpeedLabel];
    [self syncShowHandBtn];
    [gPanelTimer invalidate];
    gPanelTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t){
        [RKOverlay syncDefendLine];
    }];
}

+ (void)speedChanged:(UISlider *)s {
    gAutoTick = s.value;
    [[NSUserDefaults standardUserDefaults] setDouble:gAutoTick forKey:kAutoTickKey];
    [self syncSpeedLabel];
}

+ (void)syncSpeedLabel {
    gSpeedLabel.text = [NSString stringWithFormat:@"타일당 %.2f초", gAutoTick];
    [self syncShowHandBtn];
    [self syncDefendLine];
}

// The block + shed checkbox and the line under it, like the rig's.
+ (void)syncDefendLine {
    if (!gDefendBtn) return;
    [gDefendBtn setTitle:gDefend ? @"☑ 막기+털기 (호스트, 상대 손패 사용)" : @"☐ 막기+털기 (호스트, 상대 손패 사용)"
                forState:UIControlStateNormal];
    const int code = rkDefendGate(NULL);
    const BOOL ok = code == RK_GATE_OK;
    gDefendBtn.alpha = ok ? 1.0 : 0.55;
    NSString *why = [NSString stringWithUTF8String:rkGateWhy(code)] ?: @"?";
    if (ok) {
        gDefendNoteLabel.text = gDefend ? @"이 판에서 동작 (첫 등록 뒤, 뽑을 차례에)" : @"이 판에서 사용 가능";
        gDefendNoteLabel.textColor = [UIColor systemGreenColor];
    } else if (code == RK_GATE_NODATA) {
        gDefendNoteLabel.text = @"대전 중이 아님 — 호스트에서만 동작";
        gDefendNoteLabel.textColor = [UIColor lightGrayColor];
    } else {
        gDefendNoteLabel.text = [NSString stringWithFormat:@"이 판에서는 안 됨: %@ (AUTO는 그대로)", why];
        gDefendNoteLabel.textColor = [UIColor systemOrangeColor];
    }
}

+ (void)toggleDefend {
    gDefend = !gDefend;
    [[NSUserDefaults standardUserDefaults] setBool:gDefend forKey:kDefendKey];
    [self syncDefendLine];
    [self toast:gDefend ? @"막기+털기 켬 — 호스트에서 첫 등록 뒤 적용" : @"막기+털기 끔"];
}

+ (void)hideSpeedPanel {
    [gPanelTimer invalidate];
    gPanelTimer = nil;
    [gSpeedPanel removeFromSuperview];
    gSpeedPanel = nil;
    gSpeedLabel = nil;
    gShowHandBtn = nil;
    gDefendBtn = nil;
    gDefendNoteLabel = nil;
}

+ (void)styleAuto:(BOOL)on {
    gAutoBtn.backgroundColor = on ? [[UIColor systemRedColor] colorWithAlphaComponent:0.95]
                                  : [[UIColor systemOrangeColor] colorWithAlphaComponent:0.9];
    [gAutoBtn setTitle:on ? @"⏹ 중지" : @"⚙︎ AUTO" forState:UIControlStateNormal];
}
// One-shot: log every board/rack tile with its grid coords. This is how we learn
// the board coordinate convention for auto-place — read-only, on the tile-gather
// path that SOLVE already exercises (no extra hooks; hooking the move path and
// deep-dumping generic-heavy classes both destabilised the game when tried).
// Resolve the solver's sets into the concrete tiles that will form them (see
// rkResolvePicks). Returns an array of arrays of the gathered tile dicts
// themselves (board tiles preferred, so we move as few as possible). pool is the
// pick array rkSolveGathered built from `tiles` for this result.
static NSArray<NSArray *> *rkResolveSetTiles(const RKResult *res, NSArray *tiles,
                                             RKPickTile *pool, int nPool) {
    static int idx[RK_MAX_SETS * NNUM], off[RK_MAX_SETS], len[RK_MAX_SETS];
    for (int i = 0; i < nPool; i++) pool[i].used = 0;
    int ns = rkResolvePicks(res, pool, nPool, idx, RK_MAX_SETS * NNUM, off, len, RK_MAX_SETS);
    NSMutableArray *sets = [NSMutableArray arrayWithCapacity:(NSUInteger)ns];
    for (int s = 0; s < ns; s++) {
        NSMutableArray *set = [NSMutableArray arrayWithCapacity:(NSUInteger)len[s]];
        for (int k = 0; k < len[s]; k++) [set addObject:tiles[(NSUInteger)pool[idx[off[s] + k]].src]];
        [sets addObject:set];
    }
    return sets;
}

// Tiles in my rack, -1 when nothing was read.
static int rkMyRackCount(NSArray *tiles) {
    if (!tiles.count) return -1;
    int n = 0;
    for (NSDictionary *t in tiles)
        if ([t[@"loc"] intValue] == 1 && [t[@"mine"] boolValue]) n++;
    return n;
}

// AUTO is a mode now: while it is on, every one of my turns is played by itself
// (rkTurnPoll decides when). On my turn it solves; if every rack tile can go down
// (going out) it is placed (placeTiles) and the turn confirmed, otherwise a tile
// is drawn. Nothing
// happens on other players' turns, or when whose turn it is cannot be read.
+ (void)autoTap {
    if (gWinMode || gWinTimer) [self stopWinMode:nil];
    else if (gTurnMode) { [self stopTurnMode:@"AUTO 끔"]; return; }
    ensureHooksMainThread();
    gWinMode = NO;
    gRigDeck = NO;
    gRigApplied = NO;
    gRigNIDs = 0;
    gTurnMode = YES;
    gTurnStartedAt = CFAbsoluteTimeGetCurrent();
    memset(&gTurn, 0, sizeof(gTurn));
    gTurnLastMine = -2;
    gTurnLastView = gView;
    [self styleAuto:YES];
    [self toast:@"AUTO 켜짐 — 내 차례를 기다리는 중 (길게 누르면 설정)"];
    [gTurnTimer invalidate];
    gTurnTimer = [NSTimer scheduledTimerWithTimeInterval:kTurnPoll repeats:YES block:^(NSTimer *t) {
        [RKOverlay turnTick];
    }];
    [self turnTick];
}

+ (void)stopTurnMode:(NSString *)why {
    [gTurnTimer invalidate]; gTurnTimer = nil;
    [gAutoTimer invalidate]; gAutoTimer = nil;
    gTurnMode = NO;
    if (gWinMode) {
        gWinMode = NO; gRigDeck = NO; gRigApplied = NO; gRigTurnDone = NO; gRigNIDs = 0;
        [self styleWin:NO];
    }
    memset(&gTurn, 0, sizeof(gTurn));
    [self styleAuto:NO];
    if (why) [self toast:why];
    rkSyncVisuals();
}

// One poll of the turn: read whose turn it is and do what rkTurnPoll says.
+ (void)turnTick {
    if (!gTurnMode) return;
    NSArray *tiles = nil;
    if (!gAutoTimer) {                       // a running placement reads the board itself
        tiles = rkGatherTilesEx(0, 1, NO);   // lean read: no WorldToScreenPoint needed
        if (gView != gTurnLastView || !tiles.count) {
            memset(&gTurn, 0, sizeof(gTurn));
            gTurnLastMine = -2;
            gTurnLastView = gView;
        }
    }
    int gate = rkHostGate(NO);
    if (gate != RK_GATE_OK) {
        if (gate != RK_GATE_NODATA || CFAbsoluteTimeGetCurrent() - gTurnStartedAt > 5.0)
            [self stopTurnMode:rkGateMsg(gate)];
        return;
    }
    int mine = rkMyTurn();
    if (mine != gTurnLastMine) {
        if (mine < 0 || gTurnLastMine == -1)
            RKLOG(@"[turn] my turn: %d -> %d (phase %d)", gTurnLastMine, mine, gTurn.phase);
        if (!gWinMode) {
            if (mine < 0 && gTurn.phase == RK_PH_IDLE)
                [self toast:@"AUTO: 누구 차례인지 읽지 못함 — 아무것도 안 함"];
            else if (mine == 0 && gTurn.phase == RK_PH_IDLE)
                [self toast:@"AUTO: 상대 차례 — 대기 중"];
        }
        gTurnLastMine = mine;
    }
    switch (rkTurnPoll(&gTurn, mine, gAutoTimer != nil, CFAbsoluteTimeGetCurrent())) {
    case RK_TA_DECIDE:
        [self playOrDraw:tiles];
        break;
    case RK_TA_STOPRUN:
        [gAutoTimer invalidate]; gAutoTimer = nil;
        rkSyncVisuals();
        if (gWinMode) [self stopWinMode:@"⚡ WIN: 차례가 끝나 배치를 멈춤"];
        else [self toast:@"AUTO: 차례가 끝나 배치를 멈춤"];
        break;
    case RK_TA_END_OK:
        if (gWinMode) {
            [self stopWinMode:gTurnEndKind == 2 ? @"⚡ WIN: 드로우로 끝남 (전부 못 냄)"
                                                : @"⚡ WIN 완료"];
        } else {
            [self toast:gTurnEndKind == 2 ? @"AUTO: 한 장 뽑고 차례 넘김" : @"AUTO: 확정하고 차례 넘김"];
        }
        break;
    case RK_TA_END_RETRY: {
        int rackNow = rkMyRackCount(tiles);
        if (gTurnEndKind == 2 && rackNow >= 0 && gTurnRackAtEnd >= 0 && rackNow > gTurnRackAtEnd) {
            // The tile arrived; the turn just has not moved on yet. Keep waiting.
            gTurn.deadline = CFAbsoluteTimeGetCurrent() + kTurnEndTimeout;
        } else if (gTurnEndKind == 2) {
            // No tile came: maybe the game's one button sends ConfirmMove either
            // way. Nothing was placed this turn, so try that once.
            [self sendEndOfTurn:2 alternate:YES rack:rackNow];
        } else {
            // Never re-send a confirm: if the first one did land and the turn is
            // just slow to pass, a second could be taken as a draw.
            [self giveUpOrStopWin:gWinMode ? @"⚡ WIN: 확정했는데 차례가 안 넘어감 — 직접 확인"
                                           : @"AUTO: 확정했는데 차례가 안 넘어감 — 직접 확인해 주세요"];
        }
        break;
    }
    case RK_TA_END_FAIL:
        [self giveUpOrStopWin:gTurnEndKind == 2
            ? (gWinMode ? @"⚡ WIN: 드로우가 안 됨 — 직접 확인" : @"AUTO: 드로우가 안 됨 — 직접 뽑아 주세요")
            : (gWinMode ? @"⚡ WIN: 확정이 안 됨 — 보드를 확인해 주세요" : @"AUTO: 확정이 안 됨 — 보드를 확인해 주세요")];
        break;
    default:
        break;
    }
}

// Block + shed for a turn AUTO would draw. Returns the tiles to solve for the
// chosen play (solveTiles less any kept-back kind of my rack), or nil to draw:
// drawing is safe, the setting is off, this device is not the host, or
// a rack cannot be read. gDefendExpect: the rack tiles that play puts down;
// gDefendMsg: what to tell the player once it is placed.
+ (NSArray *)defendTiles:(NSArray *)tiles solveTiles:(NSArray *)solveTiles {
    gDefendExpect = 0; gDefendMsg = nil;
    int clients = -1;
    int code = rkDefendGate(&clients);
    if (code != RK_GATE_OK) {
        RKLOG(@"[turn] defend off: %@", [NSString stringWithUTF8String:rkGateWhy(code)]);
        return nil;
    }
    static int board[NCOL][NNUM + 1];
    static RKDefHand me, opp[RK_DEF_MAX_OPP];
    int bj = 0;
    NSString *why = nil;
    int nOpp = rkDefendRead(tiles, clients - 1, board, &bj, &me, opp, &why);
    if (nOpp <= 0) {
        RKLOG(@"[turn] defend off: %@", why ?: @"상대 없음");
        return nil;
    }
    RKDefPick pk;
    rkDefendChoose(board, bj, &me, opp, nOpp, RK_MIN_FIRST_MELD, &pk);
    RKLOG(@"[turn] defend: opp=%d why=%d hold=%d played=%d points=%d", nOpp, pk.why, pk.hold,
          pk.played, pk.points);
    if (pk.kind != RK_DEF_PLAY || pk.played <= 0) {
        if (pk.why == RK_DEF_WHY_NOPLAY) [self toast:@"AUTO 막기: 상대가 다음 차례에 끝낼 수 있음 — 낼 게 없어 뽑음"];
        return nil;
    }
    if (pk.why == RK_DEF_WHY_OUT) return nil;                // AUTO's own solve handles going out
    NSMutableArray *keep = [NSMutableArray arrayWithCapacity:solveTiles.count];
    for (NSDictionary *t in solveTiles) {
        if ([t[@"loc"] intValue] == 1 && [t[@"mine"] boolValue] && pk.hold != RK_DEF_HOLD_NONE) {
            const BOOL j = [t[@"j"] boolValue];
            if (pk.hold == RK_DEF_HOLD_JOKER ? j
                : (!j && [t[@"c"] intValue] * (NNUM + 1) + [t[@"n"] intValue] == pk.hold)) continue;
        }
        [keep addObject:t];
    }
    gDefendExpect = pk.played;
    gDefendMsg = pk.why == RK_DEF_WHY_BLOCK
        ? [NSString stringWithFormat:@"AUTO 막기: %d장 내서 상대 마무리를 막음", pk.played]
        : [NSString stringWithFormat:@"AUTO 털기: 상대를 못 막음 — %d장(%d점) 내려놓음", pk.played, pk.points];
    return keep;
}

// My turn has settled: solve, then place or draw.
+ (void)playOrDraw:(NSArray *)tiles {
    if (!tiles.count) {
        [self giveUpOrStopWin:@"AUTO: 타일을 못 읽음 — 이번 차례는 건너뜀"];
        return;
    }
    // Deck rig: wait (this decision is retried every poll) until the view shows
    // the rigged rack, so no move is planned on cards the master no longer has.
    int synced = rkRigViewSynced(tiles);
    if (synced == 0) {
        if (CFAbsoluteTimeGetCurrent() < gRigSyncUntil) {
            [self toast:@"🃏 덱 조작 반영 대기 중"];
            gTurn.seen = RK_TURN_SETTLE - 1;        // retry on the very next poll (0.5s)
            return;
        }
        gRigNIDs = 0;
        [self giveUpOrStopWin:@"🃏 화면이 갱신되지 않음 — 이번 차례는 직접 확인해 주세요"];
        return;
    }
    // Before my first meld only my own tiles may form sets (no board access), so
    // solve the rack alone and require 30 points. Unknown counts as "before".
    int fm = rkFirstMeldPending();
    BOOL pending = fm != 0;
    NSArray *solveTiles = tiles;
    if (pending) {
        NSMutableArray *rackOnly = [NSMutableArray array];
        for (NSDictionary *t in tiles)
            if ([t[@"loc"] intValue] == 1 && [t[@"mine"] boolValue]) [rackOnly addObject:t];
        solveTiles = rackOnly;
    }
    RKResult *res = &gBridgeRes;
    RKPickTile *rec = NULL; int nRec = 0;
    RKSolveStatus st = rkSolveGathered(solveTiles, YES, res, &rec, &nRec);
    if (st == RK_SOLVE_BADREAD) { [self giveUpOrStopWin:kRKBadReadMsg]; return; }
    if (st == RK_SOLVE_INFEASIBLE && !pending) {
        // Only possible with board tiles in the solve: the board itself does not
        // parse as valid sets (tiles left half-placed). Don't touch it.
        [self giveUpOrStopWin:@"AUTO: 보드를 유효한 세트로 해석 못함 — 이번 차례는 직접"];
        return;
    }
    // Before the first meld: the fewest rack tiles that reach 30 points
    // (rkFirstMeldPick), not everything the rack can form. One exception: when the
    // whole rack goes down at once (30+ points), that ends the game, so it is played.
    int meldTiles = 0;
    BOOL goOut = pending && st == RK_SOLVE_OK && rkMyRackCount(tiles) > 0 &&
                 rkRackTilesPlaced(res, 0) == rkMyRackCount(tiles) &&
                 rkResultPoints(res) >= RK_MIN_FIRST_MELD;
    int rackJokers = 0;
    for (NSDictionary *t in tiles)
        if ([t[@"loc"] intValue] == 1 && [t[@"mine"] boolValue] && [t[@"j"] boolValue]) rackJokers++;
    if (pending && !goOut && st == RK_SOLVE_OK && rkTurnJokerRetry(res, rkMyRackCount(tiles), rackJokers, 0)) {
        // A rack joker was left over: see whether the whole rack goes down with it.
        RKSolveStatus jst = rkSolveGatheredEx(solveTiles, YES, YES, res, &rec, &nRec);
        goOut = jst == RK_SOLVE_OK && rkRackTilesPlaced(res, 0) == rkMyRackCount(tiles) &&
                rkResultPoints(res) >= RK_MIN_FIRST_MELD;
        RKLOG(@"[turn] joker retry (first meld): %s", goOut ? "goes out" : "no");
    }
    if (goOut) meldTiles = rkMyRackCount(tiles);
    // The game's last round: play the most tiles, not the fewest. Before the first
    // meld that is the whole-rack solve when it reaches 30 points.
    const char *finalWhy = "no";
    const int finalRound = rkFinalRound(&finalWhy);
    BOOL finalMax = pending && !goOut && finalRound && st == RK_SOLVE_OK &&
                    rkRackTilesPlaced(res, 0) > 0 && rkResultPoints(res) >= RK_MIN_FIRST_MELD;
    if (finalMax) meldTiles = rkRackTilesPlaced(res, 0);
    if (pending && !goOut && !finalMax) {
        int rk[NCOL][NNUM + 1]; int jr = 0;
        memset(rk, 0, sizeof(rk));
        for (int i = 0; i < nRec; i++) {
            if (rec[i].loc != 1) continue;
            if (rec[i].j) { jr++; continue; }
            if (rec[i].c >= 0 && rec[i].c < NCOL && rec[i].n >= 1 && rec[i].n <= NNUM) rk[rec[i].c][rec[i].n]++;
        }
        meldTiles = rkFirstMeldPick(rk, jr, RK_MIN_FIRST_MELD, res);
        st = RK_SOLVE_OK;
    }
    // Before the first meld: play a 30-point meld, whatever is left on the rack.
    // After it: play only when every tile on my rack goes down this turn.
    // Otherwise draw.
    int boardJokers = 0;
    for (NSDictionary *t in solveTiles)
        if ([t[@"loc"] intValue] == 2 && [t[@"j"] boolValue]) boardJokers++;
    int rackTotal = rkMyRackCount(tiles);
    int placed = st == RK_SOLVE_OK ? rkRackTilesPlaced(res, boardJokers) : 0;
    int points = rkResultPoints(res);
    int choice = rkTurnChoiceFinal(placed, rackTotal, pending, points, RK_MIN_FIRST_MELD, finalRound);
    if (choice == RK_TURN_DRAW && !pending && st == RK_SOLVE_OK &&
        rkTurnJokerRetry(res, rackTotal, rackJokers, boardJokers)) {
        // Every numbered tile fits but a rack joker was left over: solve again with
        // every joker forced down, and go out if that places the whole rack.
        RKSolveStatus jst = rkSolveGatheredEx(solveTiles, YES, YES, res, &rec, &nRec);
        int jplaced = jst == RK_SOLVE_OK ? rkRackTilesPlaced(res, boardJokers) : -1;
        RKLOG(@"[turn] joker retry: %d/%d", jplaced, rackTotal);
        if (jplaced == rackTotal) {
            placed = jplaced;
            points = rkResultPoints(res);
            choice = rkTurnChoiceFinal(placed, rackTotal, pending, points, RK_MIN_FIRST_MELD, finalRound);
        }
    }
    RKLOG(@"[turn] decide: firstMeld=%d final=%d(%s) meldTiles=%d placed=%d/%d points=%d -> %s", fm,
          finalRound, finalWhy, meldTiles, placed, rackTotal, points,
          choice == RK_TURN_DRAW ? "draw" : pending ? "play (first meld)"
          : placed < rackTotal ? "play (last round, most tiles)" : "play (all tiles)");
    if (choice == RK_TURN_PLAY && finalRound && placed < rackTotal)
        [self toast:[NSString stringWithFormat:@"AUTO: 마지막 라운드 — 낼 수 있는 %d/%d장을 냄",
                     placed, rackTotal]];
    // Block + shed (RK_DEFEND_CORE), after my first meld, when AUTO would draw. Any
    // doubt (setting off, not the host, a rack it cannot read) leaves the draw.
    if (choice == RK_TURN_DRAW && !pending && gDefend && st == RK_SOLVE_OK && rackTotal > 0) {
        NSArray *defTiles = [self defendTiles:tiles solveTiles:solveTiles];
        if (defTiles) {
            RKSolveStatus dst = rkSolveGathered(defTiles, YES, res, &rec, &nRec);
            if (dst == RK_SOLVE_OK && rkRackTilesPlaced(res, boardJokers) == gDefendExpect) {
                RKLOG(@"[turn] defend: play %d tiles", gDefendExpect);
                if (gDefendMsg) [self toast:gDefendMsg];
                if ([self placeTiles:tiles solveTiles:defTiles res:res rec:rec count:nRec]) {
                    rkTurnRunStarted(&gTurn);
                } else {
                    rkTurnGiveUp(&gTurn);
                }
                return;
            }
            // The re-solve did not give the move that was checked: draw as before.
            RKLOG(@"[turn] defend: re-solve gave %d tiles, expected %d — drawing",
                  dst == RK_SOLVE_OK ? rkRackTilesPlaced(res, boardJokers) : -1, gDefendExpect);
        }
    }
    if (choice == RK_TURN_DRAW) {
        NSString *drawMsg = pending
            ? @"AUTO: 첫 등록 30점 부족 — 한 장 뽑는 중"
            : (placed > 0
                ? [NSString stringWithFormat:@"AUTO: 다 낼 수 없음 (%d/%d장) — 한 장 뽑는 중", placed, rackTotal]
                : @"AUTO: 낼 타일 없음 — 한 장 뽑는 중");
        [self sendEndOfTurn:2 alternate:NO rack:rackTotal];
        if (gTurn.phase == RK_PH_ENDING) [self toast:drawMsg];
        return;
    }
    if ([self placeTiles:tiles solveTiles:solveTiles res:res rec:rec count:nRec]) {
        rkTurnRunStarted(&gTurn);
    } else {
        // The solver found a play but there was nothing to move (or no board
        // rectangle): leave the turn to the player rather than guess.
        [self giveUpOrStopWin:nil];
    }
}

// kind 1: confirm after placing; kind 2: draw. alternate: a draw's retry, sent
// as ConfirmMove. rack: my rack size now (-1 unknown), to tell later whether a
// draw arrived.
+ (void)sendEndOfTurn:(int)kind alternate:(BOOL)alternate rack:(int)rack {
    gTurnEndKind = kind;
    gTurnRackAtEnd = rack;
    BOOL draw = kind == 2 && !alternate;
    BOOL fired = draw ? rkFireTurnMove("PassMove", 3) : rkFireTurnMove("ConfirmMove", 1);
    if (!fired) {
        [self giveUpOrStopWin:gWinMode ? @"⚡ WIN: 차례 끝내기 실패" : @"AUTO: 차례 끝내기 실패 (move 생성/호출 실패)"];
        return;
    }
    rkSyncVisuals();
    rkTurnEndSent(&gTurn, CFAbsoluteTimeGetCurrent(), kTurnEndTimeout);
    [self toast:kind == 2 ? @"AUTO: 한 번에 다 낼 수 없음 — 한 장 뽑는 중"
                          : (gWinMode ? @"⚡ WIN: 배치 끝 — 확정 중" : @"AUTO: 배치 끝 — 확정 중")];
}

// A placement run ended. clean: every set was completed and none abandoned.
+ (void)runFinished:(BOOL)clean {
    if (!gTurnMode || gTurn.phase != RK_PH_BUSY) return;
    if (!clean) {
        [self giveUpOrStopWin:gWinMode ? @"⚡ WIN: 못 놓은 세트가 있어 확정 안 함"
                                       : @"AUTO: 못 놓은 세트가 있어 확정 안 함 — 직접 확인해 주세요"];
        return;
    }
    // Give the last move a moment to land before confirming, and confirm only if
    // it is still this turn and still mine.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!gTurnMode || gTurn.phase != RK_PH_BUSY || gAutoTimer) return;
        if (rkMyTurn() != 1) return;          // the next poll sorts out the phase
        [RKOverlay sendEndOfTurn:1 alternate:NO rack:-1];
    });
}

// Place the solved sets through the game's own move path (one run of gAutoTimer).
// tiles: everything gathered (board occupancy); solveTiles: what was solved, which
// rec/res index into. Returns NO (with a toast) when there is nothing to place.
//
// Layout starts *below* everything currently on the board. That keeps the target
// cells disjoint from the source cells, so no move can ever land on a tile that
// hasn't moved yet — with an in-place layout the ordering constraints become a
// real dependency graph. Confirming is the caller's business (runFinished).
+ (BOOL)placeTiles:(NSArray *)tiles solveTiles:(NSArray *)solveTiles res:(RKResult *)res
               rec:(RKPickTile *)rec count:(int)nRec {
    int bx = 0, bw = 0, by = 0, bh = 0;
    if (!rkBoardBounds(tiles, &bx, &bw, &by, &bh)) { [self toast:@"보드 크기 못 읽음"]; return NO; }

    NSArray<NSArray *> *sets = rkResolveSetTiles(res, solveTiles, rec, nRec);
    if (!sets.count) { [self toast:@"배치할 세트 없음"]; return NO; }

    // Full target layout: every set in the solved configuration gets a home,
    // packed left-to-right with one blank column between sets, wrapping rows
    // inside the real board rectangle. This is the whole point of AUTO — the
    // solution generally rearranges the table, which is exactly what is painful
    // to follow by hand from the overlay lines.
    // Lay every set out fresh, starting on the first row *below* everything
    // currently on the board, and let the board grow downward to fit.
    //
    // Two earlier layouts failed here. Packing into the existing rectangle cannot
    // work: 15 sets with a blank column between them need more than the 12x4 the
    // board starts at, so sets overflowed and were dropped. Pinning the sets that
    // were already correct made it worse — it fragmented the free space and left
    // no spare cell, so deadlocks could not be broken either. Starting below the
    // content keeps every destination clear of tiles that have not moved yet, so
    // no move can be blocked and no eviction is needed.
    // Play MY tiles into the sets the solver picked, and leave the board alone.
    //
    // Measured over many runs: rack -> board moves are accepted, board -> board
    // moves never are. Every attempt to relay the table (whole-set moves, growing
    // the board to make room, ordering by source safety) ended with every move
    // refused, while the runs that actually placed tiles were all rack -> board.
    // So do the part that works, which is also the part that matters: put down
    // what SOLVE says to put down.
    //
    // Board->board moves are legal now that the payload is right (attach = -1), so
    // plan the way a player actually rearranges: build each set the solver asked
    // for in free space and move its tiles there, instead of bolting rack tiles
    // onto whatever block happens to sit next door. That old rule could not express
    // "pull Blue 4 out of the group of 4s to start a Blue 4-5-6 run", which is the
    // shape most of the solver's answers take.
    static char occ[64][64];
    memset(occ, 0, sizeof(occ));
    for (NSDictionary *t in tiles) {
        if ([t[@"loc"] intValue] != 2) continue;
        int cx = [t[@"gx"] intValue] - bx, cy = [t[@"gy"] intValue] - by;
        if (cx >= 0 && cx < 64 && cy >= 0 && cy < 64) occ[cy][cx] = 1;
    }

    // A set is already done when its tiles are all on the board, in one row, in
    // consecutive cells, with a blank or the board edge at each end. Leave those
    // untouched.
    NSMutableArray *todo = [NSMutableArray array];
    for (NSArray *set in sets) {
        BOOL allBoard = YES; int row = INT_MIN, lo = INT_MAX, hi = INT_MIN;
        for (NSDictionary *t in set) {
            if ([t[@"loc"] intValue] != 2) { allBoard = NO; break; }
            int gx = [t[@"gx"] intValue], gy = [t[@"gy"] intValue];
            if (row == INT_MIN) row = gy; else if (gy != row) { allBoard = NO; break; }
            lo = MIN(lo, gx); hi = MAX(hi, gx);
        }
        BOOL done = allBoard && (hi - lo + 1) == (int)set.count;
        if (done) {
            int r = row - by, l = lo - bx - 1, rr = hi - bx + 1;
            if (r >= 0 && r < 64) {
                if (l >= 0 && l < 64 && occ[r][l]) done = NO;
                if (rr >= 0 && rr < bw && rr < 64 && occ[r][rr]) done = NO;
            }
        }
        if (!done) [todo addObject:set];
    }
    if (!todo.count) { [self toast:@"배치할 세트 없음"]; return NO; }

    // Vacate-first ordering: board-resident sets go before pure-rack sets (so whole-set
    // drops do not eat free strips needed by board rearrangements), and among board-resident
    // sets, any set that currently occupies a cell directly adjacent to another set's core
    // moves first to unblock it. Pure-rack sets pack longest first.
    NSUInteger nTodo = todo.count;
    int boardCnt[RK_MAX_SETS] = {0}, coreRowA[RK_MAX_SETS] = {0}, coreLA[RK_MAX_SETS] = {0},
        coreRA[RK_MAX_SETS] = {0}, coreLenA[RK_MAX_SETS] = {0}, unblocks[RK_MAX_SETS] = {0};
    for (NSUInteger i = 0; i < nTodo && i < RK_MAX_SETS; i++) {
        NSArray *set = todo[i];
        int sn = (int)set.count;
        for (int a = 0; a < sn; a++) {
            NSDictionary *ta = set[a];
            if ([ta[@"loc"] intValue] != 2) continue;
            boardCnt[i]++;
            int row = [ta[@"gy"] intValue], x0 = [ta[@"gx"] intValue], len = 1, prev = x0;
            for (int b = a + 1; b < sn; b++) {
                NSDictionary *tb = set[b];
                if ([tb[@"loc"] intValue] != 2 || [tb[@"gy"] intValue] != row || [tb[@"gx"] intValue] != prev + 1) break;
                prev = [tb[@"gx"] intValue]; len++;
            }
            if (len > coreLenA[i]) { coreLenA[i] = len; coreRowA[i] = row; coreLA[i] = x0; coreRA[i] = x0 + len - 1; }
        }
    }
    for (NSUInteger i = 0; i < nTodo && i < RK_MAX_SETS; i++) {
        if (!boardCnt[i]) continue;
        for (NSDictionary *t in todo[i]) {
            if ([t[@"loc"] intValue] != 2) continue;
            int gx = [t[@"gx"] intValue], gy = [t[@"gy"] intValue];
            for (NSUInteger j = 0; j < nTodo && j < RK_MAX_SETS; j++) {
                if (i == j || !coreLenA[j] || gy != coreRowA[j]) continue;
                if (gx == coreLA[j] - 1 || gx == coreRA[j] + 1) unblocks[i]++;
            }
        }
    }
    const int *bcPtr = boardCnt, *ubPtr = unblocks;
    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithCapacity:nTodo];
    for (NSUInteger i = 0; i < nTodo; i++) [order addObject:@(i)];
    [order sortUsingComparator:^NSComparisonResult(NSNumber *na, NSNumber *nb) {
        NSUInteger ia = na.unsignedIntegerValue, ib = nb.unsignedIntegerValue;
        int ba = ia < RK_MAX_SETS ? bcPtr[ia] : 0, bb = ib < RK_MAX_SETS ? bcPtr[ib] : 0;
        if ((ba > 0) != (bb > 0)) return ba > 0 ? NSOrderedAscending : NSOrderedDescending;
        if (ba > 0) {
            int ua = ia < RK_MAX_SETS ? ubPtr[ia] : 0, ub = ib < RK_MAX_SETS ? ubPtr[ib] : 0;
            if (ua != ub) return ua > ub ? NSOrderedAscending : NSOrderedDescending;
            if (ba != bb) return ba > bb ? NSOrderedAscending : NSOrderedDescending;
            NSUInteger ca = [todo[ia] count], cb = [todo[ib] count];
            if (ca != cb) return ca < cb ? NSOrderedAscending : NSOrderedDescending;
        } else {
            NSUInteger ca = [todo[ia] count], cb = [todo[ib] count];
            if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
        }
        return NSOrderedSame;
    }];

    NSMutableArray *plans = [NSMutableArray arrayWithCapacity:nTodo];
    for (NSNumber *ni in order) [plans addObject:todo[ni.unsignedIntegerValue]];

    // Assemble set by set, always reading where tiles ACTUALLY are.
    [gAutoTimer invalidate];
    if (!gWinMode) [self styleAuto:YES];

    // The plan's tile lists are fixed for the run, so pull out once, as C arrays,
    // what the tick needs from them: each set's card ids (the decision), the Card*
    // captured with them (rkBuildMove writes MoveType through it), and colour and
    // number (log lines only).
    NSUInteger nSets = plans.count, nTiles = 0;
    for (NSArray *ts in plans) nTiles += ts.count;
    NSMutableData *planMem  = [NSMutableData dataWithLength:sizeof(RKPlan)];
    NSMutableData *setMem   = [NSMutableData dataWithLength:MAX(nSets, (NSUInteger)1) * sizeof(RKPlanSet)];
    NSMutableData *queueMem = [NSMutableData dataWithLength:MAX(nSets, (NSUInteger)1) * sizeof(int)];
    NSMutableData *idMem    = [NSMutableData dataWithLength:MAX(nTiles, (NSUInteger)1) * sizeof(int)];
    NSMutableData *cardMem  = [NSMutableData dataWithLength:MAX(nTiles, (NSUInteger)1) * sizeof(void *)];
    NSMutableData *faceMem  = [NSMutableData dataWithLength:MAX(nTiles, (NSUInteger)1) * 2 * sizeof(int)];
    NSMutableData *pendMem  = [NSMutableData dataWithLength:sizeof(RKPending)];
    NSArray *planKeep = @[ planMem, setMem, queueMem, idMem, cardMem, faceMem, pendMem ];
    RKPending *pend = (RKPending *)pendMem.mutableBytes;      // n == 0: no move waiting
    RKPlan *plan = (RKPlan *)planMem.mutableBytes;
    RKPlanSet *planSets = (RKPlanSet *)setMem.mutableBytes;   // zero-filled
    int *planQueue = (int *)queueMem.mutableBytes;
    int *planIds = (int *)idMem.mutableBytes;
    void **planCards = (void **)cardMem.mutableBytes;
    int *planFace = (int *)faceMem.mutableBytes;               // [2k] colour, [2k+1] number
    {
        int off = 0;
        for (NSUInteger s = 0; s < nSets; s++) {
            NSArray *ts = plans[s];
            planSets[s].off = off;
            planSets[s].n = (int)ts.count;
            planQueue[s] = (int)s;
            for (NSDictionary *t in ts) {
                planIds[off] = [t[@"id"] intValue];
                planCards[off] = (void *)(uintptr_t)[t[@"cptr"] unsignedLongLongValue];
                planFace[2 * off] = [t[@"c"] intValue];
                planFace[2 * off + 1] = [t[@"n"] intValue];
                off++;
            }
        }
        plan->ids = planIds; plan->sets = planSets; plan->queue = planQueue;
        plan->qcount = (int)nSets;
        plan->nsets = (int)nSets;
    }

    __block int ticks = 0, done = 0, idle = 0, refused = 0;   // done = verified moves only
    gLastExec = nil;
    __block NSTimeInterval t0 = CFAbsoluteTimeGetCurrent();   // to report how long a run takes
    __block NSTimeInterval acc = 0;
    // Board rectangle as last read. The game grows the board during a run
    // (EnlargeBoardByOneRow / UpdateBoardSize), so every acting tick re-reads it
    // and keeps these values only when the read fails.
    __block int rbx = bx, rby = by, rbw = bw, rbh = bh;
    gAutoTimer = [NSTimer scheduledTimerWithTimeInterval:kAutoPoll repeats:YES block:^(NSTimer *tm) {
        acc += kAutoPoll;
        if (acc + 1e-6 < gAutoTick) return;
        acc = 0;
        (void)planKeep;                      // keeps the plan arrays alive with the timer
        // Catch the 3D tiles up with whatever the game applied since the last
        // call — a move can land after the invoke that fired it returned.
        rkSyncVisuals();
        // Positions are re-read from the live game objects on every acting tick
        // (the game compacts rows as moves land), but only the four fields the
        // decision uses — see rkReadLiveTiles. gView is the view rkGatherTiles
        // found when this run started (or refreshed since); rkApplyMove and
        // rkSyncVisuals dereference the same pointer.
        RKLiveTile *live = NULL;
        int liveN = rkReadLiveTiles(gView, &live);
        RKLiveIndex *L = &gAutoIndex;
        if (liveN) {
            int nbx = 0, nbw = 0, nby = 0, nbh = 0;
            if (rkBoardBounds(nil, &nbx, &nbw, &nby, &nbh)) { rbx = nbx; rbw = nbw; rby = nby; rbh = nbh; }
            rkIndexLive(L, live, liveN, rbx, rby, rbw, rbh);
            // Verify the move fired last tick. FireMoveMadeEvent returning without
            // an exception says nothing about whether the game took it: if none of
            // its tiles changed location or cell, it was refused (or a no-op). Only
            // verified moves count, and a refused one does not reset idle — it
            // goes back to rkAutoStep, which escalates instead of re-issuing it.
            int moved = rkPendVerify(pend, L);
            if (moved >= 0) {
                int pset = pend->set;
                pend->n = 0;
                int couldGrow = !plan->noGrow;
                rkAutoFeedback(plan, pset, !moved);
                if (couldGrow && plan->noGrow)
                    RKLOG(@"[grow] board kept rows %d..%d: no more drops past it this run",
                          L->by, L->by + L->bh - 1);
                if (moved) { done++; idle = 0; }
                else {
                    refused++; idle++;
                    RKLOG(@"[refused] set %d: no moved tile changed place (%d refused this run)\n  %@",
                          pset, refused, gLastExec ?: @"(move not recorded)");
                }
            }
        }

        // Handle as many bookkeeping steps as needed in this tick and stop only
        // once a move actually goes out (rkAutoStep). Finishing a set used to
        // `return`, so the whole pacing interval elapsed with nothing happening —
        // that was the pause between sets.
        BOOL over = (++ticks > 300 || !liveN || idle > 30);
        RKMove mv;
        int stepped = 0;
        if (!over && plan->qcount) {
            stepped = rkAutoStep(L, plan, &idle, &mv);
            if (rkLogOn()) {
                int ne = MIN(plan->evN, (int)RK_EV_CAP);
                for (int e = 0; e < ne; e++) {
                    int es = plan->evSet[e];
                    const RKSetState *est = (es >= 0 && es < (int)nSets) ? &planSets[es].st : NULL;
                    RKLOG(@"[%s] set %d: %s (moves %d/%d)",
                          plan->evKind[e] <= RK_EV_DIRTY_RELOCATE ? "escalate" : "giveup", es,
                          rkEventName(plan->evKind[e]), est ? est->moves : -1,
                          est ? rkSetBudget(planSets[es].n) : -1);
                }
                if (plan->evN > ne) RKLOG(@"[giveup] ... %d more events not itemised", plan->evN - ne);
            }
        }
        static const char *CC[4] = { "K", "Bl", "R", "Y" };
        // Stall watch: when a set stalls (escalated or given up for repeating a
        // refused/unchanged move), dump the plan so we can see whether two sets
        // are fighting over a duplicate value (the solver names tiles by
        // colour+number; rkPickNear picks a copy greedily).
        if (rkLogOn() && liveN) {
            int stallSet = -1;
            for (int e = 0; e < MIN(plan->evN, (int)RK_EV_CAP); e++)
                if (plan->evKind[e] == RK_EV_STALL_RELOCATE || plan->evKind[e] == RK_EV_GIVEUP_STALL)
                    stallSet = plan->evSet[e];
            if (stallSet >= 0) {
                RKLOG(@"[STALL] set %d stalled; remaining %lu sets:", stallSet, (unsigned long)plan->qcount);
                for (int q = 0; q < plan->qcount; q++) {
                    const RKPlanSet *ps = &planSets[plan->queue[q]];
                    NSMutableString *ln = [NSMutableString string];
                    for (int k = 0; k < ps->n; k++) {
                        int ti = ps->off + k, c = planFace[2 * ti];
                        const RKLiveTile *pp = rkLiveById(L, planIds[ti]);
                        if (pp) [ln appendFormat:@"%s%d#%d@%d(%d,%d) ", (c>=0&&c<4)?CC[c]:"?",
                                 planFace[2 * ti + 1], planIds[ti], pp->loc, pp->gx, pp->gy];
                        else    [ln appendFormat:@"%s%d#%d@(null)(-,-) ", (c>=0&&c<4)?CC[c]:"?",
                                 planFace[2 * ti + 1], planIds[ti]];
                    }
                    RKLOG(@"[STALL]   set[%@]", ln);
                }
            }
        }
        plan->evN = 0;                       // logged; a tick that skips rkAutoStep must not re-log them

        if (over || !plan->qcount) {
            [tm invalidate]; gAutoTimer = nil;
            if (!gTurnMode) [RKOverlay styleAuto:NO];
            rkSyncVisuals();
            // Report elapsed time: a turn is on a 30 s clock, so whether a run
            // fits is a measurement, not a guess. The last move was verified
            // above, so the counts are final.
            NSString *msg = [NSString stringWithFormat:@"자동배치 종료 — %d수 (거부 %d) %.1f초 (남은 세트 %lu)",
                             done, refused, CFAbsoluteTimeGetCurrent() - t0, (unsigned long)plan->qcount];
            if (plan->abandoned > 0)
                msg = [msg stringByAppendingFormat:@" — 포기한 세트 %d개", plan->abandoned];
            [RKOverlay toast:msg];
            if (refused || plan->abandoned > 0 || plan->qcount)
                RKLOG(@"[run] ended: %d moves, %d refused, %d sets given up, %lu left, %.1f s%s",
                      done, refused, plan->abandoned > 0 ? plan->abandoned : 0,
                      (unsigned long)plan->qcount, CFAbsoluteTimeGetCurrent() - t0,
                      ticks > 300 ? " (tick limit)" : !liveN ? " (board unreadable)" : idle > 30 ? " (idle limit)" : "");
            // The game may still be applying the last move; sync twice more unless
            // a new run has taken over (it syncs on its own) or the view is gone.
            for (int k = 0; k < 2; k++) {
                double delay = k == 0 ? 0.3 : 1.0;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    if (gAutoTimer != nil || !gView) return;
                    rkSyncVisuals();
                });
            }
            [RKOverlay runFinished:(plan->qcount == 0 && plan->abandoned == 0)];
            return;
        }
        if (!stepped) { rkSyncVisuals(); return; }
        if (mv.set < 0 || mv.set >= (int)nSets) { rkSyncVisuals(); return; }   // cannot happen; guards the indexing
        int base = planSets[mv.set].off + mv.start;

        if (rkLogOn()) {
            NSMutableString *w = [NSMutableString string];
            for (int k = 0; k < mv.len; k++) {
                int ti = base + k, c = planFace[2 * ti];
                const RKLiveTile *pp = rkLiveById(L, planIds[ti]);
                if (pp) [w appendFormat:@"%s%d#%d@%d(%d,%d) ", (c>=0&&c<4)?CC[c]:"?",
                         planFace[2 * ti + 1], planIds[ti], pp->loc, pp->gx, pp->gy];
                else    [w appendFormat:@"%s%d#%d@(null)((null),(null)) ", (c>=0&&c<4)?CC[c]:"?",
                         planFace[2 * ti + 1], planIds[ti]];
            }
            // Not logged as it goes out: printed with [refused] if the game turns it down.
            gLastExec = [NSString stringWithFormat:
                @"core=[i=%d len=%d row=%d x=%d..%d] n=%d move[%@] -> (%d,%d) attach=%d set=%d esc=%d rep=%d moves=%d/%d",
                mv.coreI, mv.coreLen, mv.coreRow, mv.coreL, mv.coreR, mv.n, w, mv.tx, mv.ty, mv.attach,
                mv.set, mv.esc, mv.rep, mv.moves, mv.budget];
        }
        // Where the moved tiles are now, so the next tick can tell whether the
        // game did anything with the move.
        rkPendRecord(pend, L, plan, &mv);
        void *md = rkBuildMove(planIds + base, planCards + base, mv.len, mv.tx, mv.ty, mv.attach);
        BOOL fired = md ? rkApplyMove(md) : NO;
        if (!fired) {
            // Never reached the game (build failed or the invoke threw): nothing to
            // verify, report it straight back as refused.
            pend->n = 0;
            rkAutoFeedback(plan, mv.set, 1);
            refused++; idle++;
            RKLOG(@"[refused] set %d: move not fired (build/invoke failed)\n  %@", mv.set,
                  gLastExec ?: @"(move not recorded)");
        }
        rkSyncVisuals();          // model moved; drag the 3D tiles to match
        [RKOverlay toast:[NSString stringWithFormat:@"배치 중 %d수 (거부 %d) %.1f초 — 세트 %lu개 남음",
                          done, refused, CFAbsoluteTimeGetCurrent() - t0, (unsigned long)plan->qcount]];
    }];
    return YES;
}
+ (void)ensure {
    if (gWin) return;
    NSArray *scenes = [UIApplication sharedApplication].connectedScenes.allObjects;
    UIWindowScene *scene = nil;
    for (UIScene *s in scenes)
        if ([s isKindOfClass:[UIWindowScene class]] &&
            s.activationState == UISceneActivationStateForegroundActive) { scene = (UIWindowScene *)s; break; }
    if (!scene)   // fall back to any window scene, then to keyWindow's scene
        for (UIScene *s in scenes)
            if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
    static int logged = 0;
    if (logged < 8) { logged++;
         }
    if (!scene) return;   // try again later
    rkBoot("overlay-making-window");
    RKPassWindow *win = [[RKPassWindow alloc] initWithWindowScene:scene];
    win.frame = scene.coordinateSpace.bounds;
    win.windowLevel = (UIWindowLevel)1000000;   // above Unity's window
    win.backgroundColor = [UIColor clearColor];
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = [UIColor clearColor];
    win.rootViewController = vc;
    win.hidden = NO;
    gWin = win;
    UIView *root = vc.view;
    CGRect b = win.bounds;
    // Hand view button (hidden by default; toggled from AUTO settings panel)
    UIButton *btn = rkMakeButton(@"👁 손패", [UIColor systemGreenColor],
                                 CGRectMake(b.size.width - 92, 20, 78, 40),
                                 self, @selector(toggle));
    btn.hidden = YES;
    [root addSubview:btn];
    gBtn = btn;

    // WIN button: deck rig + auto play everything
    UIButton *wb = rkMakeButton(@"⚡ WIN", [UIColor systemPurpleColor],
                                CGRectMake(b.size.width - 92, 60, 78, 40),
                                self, @selector(winTap));
    [root addSubview:wb];
    gWinBtn = wb;

    // AUTO button: auto play only (no deck rig)
    UIButton *ab = rkMakeButton(@"⚙︎ AUTO", [UIColor systemOrangeColor],
                                CGRectMake(b.size.width - 92, 106, 78, 40),
                                self, @selector(autoTap));
    UILongPressGestureRecognizer *hold =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                      action:@selector(holdAuto:)];
    hold.minimumPressDuration = 0.5;
    [ab addGestureRecognizer:hold];
    [root addSubview:ab];
    gAutoBtn = ab;
    rkLoadAutoTick();

    // Full-screen transparent draw layer for AR highlights/lines (touch passes through).
    RKDrawView *dv = [[RKDrawView alloc] initWithFrame:b];
    dv.backgroundColor = [UIColor clearColor];
    dv.opaque = NO;
    dv.userInteractionEnabled = NO;
    dv.hidden = YES;
    [root addSubview:dv];
    gDraw = dv;

    // Small toast label at top-centre for the summary line.
    UILabel *toast = [[UILabel alloc] initWithFrame:CGRectMake(60, 8, b.size.width - 160, 30)];
    toast.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.75];
    toast.textColor = [UIColor whiteColor];
    toast.font = [UIFont boldSystemFontOfSize:13];
    toast.textAlignment = NSTextAlignmentCenter;
    toast.layer.cornerRadius = 8; toast.layer.masksToBounds = YES;
    toast.numberOfLines = 1; toast.adjustsFontSizeToFitWidth = YES;
    toast.hidden = YES;
    [root addSubview:toast];
    gToast = toast;

    if (gShowHand) [self syncHandState];
    rkBoot("overlay-built");
    // Keep the buttons on top and run opponent draw rig whenever this device is host
    // (independent of AUTO / WIN).
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *tm){
        if (wb.superview) [wb.superview bringSubviewToFront:wb];
        if (ab.superview) [ab.superview bringSubviewToFront:ab];
        // Arm the capture/observation hooks here rather than from the AUTO button,
        // so they are in place for moves the player makes by hand too.
        ensureHooksMainThread();
        rkDrawRigTick();
    }];

}
+ (void)drag:(UIPanGestureRecognizer *)g {
    UIView *host = g.view.superview;
    CGPoint t = [g translationInView:host];
    CGPoint c = CGPointMake(g.view.center.x + t.x, g.view.center.y + t.y);
    // Keep it reachable: a button dragged past the edge cannot be dragged back.
    CGFloat hw = g.view.bounds.size.width / 2, hh = g.view.bounds.size.height / 2;
    c.x = MAX(hw, MIN(host.bounds.size.width  - hw, c.x));
    c.y = MAX(hh, MIN(host.bounds.size.height - hh, c.y));
    g.view.center = c;
    [g setTranslation:CGPointZero inView:host];
}
@end

static void *overlayEntry(void *unused) {
    // Retry until a foreground scene exists, then build the overlay on main.
    for (int i = 0; i < 1200; i++) {
        __block BOOL done = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{ [RKOverlay ensure]; done = (gWin != nil); });
        if (done) return NULL;
        usleep(250000);
    }
    return NULL;
}

// The actual start-up: arm the ad-view-controller hook and get the recon, ad and
// overlay workers going.
static void rkStartUp(void) {
    rkBoot("startup-enter");
    %init(VCDiag);
    rkBoot("vcdiag-armed");
    pthread_t th; pthread_create(&th, NULL, reconEntry, NULL); pthread_detach(th);
    pthread_t th2; pthread_create(&th2, NULL, adEntry, NULL); pthread_detach(th2);
    pthread_t th3; pthread_create(&th3, NULL, overlayEntry, NULL); pthread_detach(th3);
    rkBoot("threads-started");
}

%ctor {
    @autoreleasepool {
#if RK_STANDALONE
        // Injected through LC_LOAD_DYLIB, this constructor runs during dyld
        // initialisation — much earlier than a jailbreak loader would bring the
        // tweak in, and before UIKit has been set up. Hooking ObjC classes and
        // starting UI threads that early is not safe, so hand the work to the main
        // queue, which is first serviced once the app is actually running.
        rkBoot("ctor");
        dispatch_async(dispatch_get_main_queue(), ^{ rkStartUp(); });
#else
        rkStartUp();
#endif
    }
}
