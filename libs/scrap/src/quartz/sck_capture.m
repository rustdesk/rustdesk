#import <CoreGraphics/CoreGraphics.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stddef.h>
#import <stdint.h>

#if defined(__has_include)
#if __has_include(<ScreenCaptureKit/ScreenCaptureKit.h>)
#define SCRAP_HAS_SCK 1
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#else
#define SCRAP_HAS_SCK 0
#endif
#else
#define SCRAP_HAS_SCK 0
#endif

typedef void (*scrap_sck_frame_cb)(
    const uint8_t *base_address,
    size_t width,
    size_t height,
    size_t bytes_per_row,
    void *user_data);

enum {
    SCRAP_SCK_OK = 0,
    SCRAP_SCK_ERR_UNAVAILABLE = -1,
    SCRAP_SCK_ERR_INVALID_ARGS = -2,
    SCRAP_SCK_ERR_CONTENT_TIMEOUT = -3,
    SCRAP_SCK_ERR_CONTENT_FAILED = -4,
    SCRAP_SCK_ERR_DISPLAY_NOT_FOUND = -5,
    SCRAP_SCK_ERR_ADD_OUTPUT_FAILED = -6,
    SCRAP_SCK_ERR_START_TIMEOUT = -7,
    SCRAP_SCK_ERR_START_FAILED = -8,
    SCRAP_SCK_ERR_MAIN_THREAD = -9,
    SCRAP_SCK_ERR_EXCEPTION = -10,
};

#if SCRAP_HAS_SCK

static void *const kScrapSckQueueKey = (void *)&kScrapSckQueueKey;

static void *scrap_sck_framework_handle(void) {
    static void *sHandle = NULL;
    static dispatch_once_t sOnce;
    dispatch_once(&sOnce, ^{
        sHandle = dlopen(
            "/System/Library/Frameworks/ScreenCaptureKit.framework/ScreenCaptureKit",
            RTLD_LAZY | RTLD_LOCAL);
    });
    return sHandle;
}

static NSString *scrap_sck_frame_info_status_key(void) {
    static NSString *sKey = nil;
    static dispatch_once_t sOnce;
    dispatch_once(&sOnce, ^{
        void *handle = scrap_sck_framework_handle();
        if (handle != NULL) {
            NSString *const *sym =
                (NSString *const *)dlsym(handle, "SCStreamFrameInfoStatus");
            if (sym != NULL && *sym != nil) {
                sKey = *sym;
            }
        }
    });
    return sKey;
}

API_AVAILABLE(macos(12.3))
@interface ScrapSckCapture : NSObject <SCStreamOutput, SCStreamDelegate> {
@public
    _Atomic bool _stopped;
    _Atomic bool _streamErrored;
}
@property(nonatomic, strong) SCStream *stream;
@property(nonatomic, strong) dispatch_queue_t sampleQueue;
@property(nonatomic, assign) scrap_sck_frame_cb callback;
@property(nonatomic, assign) void *userData;
@property(nonatomic, assign) size_t expectedWidth;
@property(nonatomic, assign) size_t expectedHeight;
@end

API_AVAILABLE(macos(12.3))
@implementation ScrapSckCapture

- (instancetype)initWithCallback:(scrap_sck_frame_cb)callback
                        userData:(void *)userData
                     sampleQueue:(dispatch_queue_t)sampleQueue
                   expectedWidth:(size_t)expectedWidth
                  expectedHeight:(size_t)expectedHeight {
    self = [super init];
    if (self != nil) {
        atomic_init(&_stopped, false);
        atomic_init(&_streamErrored, false);
        _callback = callback;
        _userData = userData;
        _sampleQueue = sampleQueue;
        _expectedWidth = expectedWidth;
        _expectedHeight = expectedHeight;
    }
    return self;
}

- (void)stream:(SCStream *)stream
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
                   ofType:(SCStreamOutputType)type {
    (void)stream;
    if (type != SCStreamOutputTypeScreen || sampleBuffer == NULL) {
        return;
    }
    if (atomic_load_explicit(&_stopped, memory_order_acquire)) {
        return;
    }
    if (!CMSampleBufferIsValid(sampleBuffer)) {
        return;
    }

    @autoreleasepool {
        @try {
            CFArrayRef attachments =
                CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
            if (attachments != NULL && CFArrayGetCount(attachments) > 0) {
                CFDictionaryRef attachment =
                    (CFDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
                NSString *statusKey = scrap_sck_frame_info_status_key();
                if (attachment != NULL && statusKey != nil) {
                    NSNumber *statusNum = (__bridge NSNumber *)CFDictionaryGetValue(
                        attachment, (__bridge const void *)statusKey);
                    if (statusNum != nil) {
                        SCFrameStatus status =
                            (SCFrameStatus)[statusNum integerValue];
                        if (status != SCFrameStatusComplete) {
                            return;
                        }
                    }
                }
            }

            CVImageBufferRef imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
            if (imageBuffer == NULL) {
                return;
            }

            CVReturn lockResult =
                CVPixelBufferLockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);
            if (lockResult != kCVReturnSuccess) {
                return;
            }

            const uint8_t *baseAddress =
                (const uint8_t *)CVPixelBufferGetBaseAddress(imageBuffer);
            size_t width = CVPixelBufferGetWidth(imageBuffer);
            size_t height = CVPixelBufferGetHeight(imageBuffer);
            size_t bytesPerRow = CVPixelBufferGetBytesPerRow(imageBuffer);

            if (width != _expectedWidth || height != _expectedHeight) {
                // Display mode / HiDPI scale changed mid-stream: signal an error
                // so the upper layer rebuilds the capturer at the new dimensions
                // instead of silently cropping or padding.
                atomic_store_explicit(&_streamErrored, true, memory_order_release);
            } else if (baseAddress != NULL && width > 0 && height > 0 &&
                       bytesPerRow >= width * 4 &&
                       !atomic_load_explicit(&_stopped, memory_order_acquire) &&
                       _callback != NULL) {
                _callback(baseAddress, width, height, bytesPerRow, _userData);
            }

            CVPixelBufferUnlockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);
        } @catch (NSException *exception) {
            atomic_store_explicit(&_streamErrored, true, memory_order_release);
            NSLog(@"[scrap/sck] ObjC exception in sample callback: %@", exception);
        }
    }
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    atomic_store_explicit(&_streamErrored, true, memory_order_release);
    if (error != nil) {
        NSLog(@"[scrap/sck] SCStream stopped with error: %@", error);
    }
}

@end

#endif // SCRAP_HAS_SCK

bool scrap_sck_is_available(void) {
#if SCRAP_HAS_SCK
    @autoreleasepool {
        if (@available(macOS 12.3, *)) {
            if (scrap_sck_framework_handle() == NULL) {
                return false;
            }
            return NSClassFromString(@"SCShareableContent") != nil &&
                   NSClassFromString(@"SCStream") != nil &&
                   NSClassFromString(@"SCStreamConfiguration") != nil &&
                   NSClassFromString(@"SCContentFilter") != nil;
        }
    }
#endif
    return false;
}

void *scrap_sck_create(
    uint32_t display_id,
    size_t width,
    size_t height,
    int32_t queue_depth,
    bool show_cursor,
    bool scales_to_fit,
    double min_frame_interval_sec,
    scrap_sck_frame_cb callback,
    void *user_data,
    int32_t *out_error_code) {
    if (out_error_code != NULL) {
        *out_error_code = SCRAP_SCK_ERR_UNAVAILABLE;
    }

#if SCRAP_HAS_SCK
    @autoreleasepool {
        @try {
            if ([NSThread isMainThread]) {
                // Avoid blocking the UI/main thread with synchronous SCK semaphores
                // (e.g. permission probes called from Flutter's platform thread).
                if (out_error_code != NULL) {
                    *out_error_code = SCRAP_SCK_ERR_MAIN_THREAD;
                }
                return NULL;
            }
            if (!scrap_sck_is_available()) {
                return NULL;
            }
            if (callback == NULL || width == 0 || height == 0) {
                if (out_error_code != NULL) {
                    *out_error_code = SCRAP_SCK_ERR_INVALID_ARGS;
                }
                return NULL;
            }

            if (@available(macOS 12.3, *)) {
                Class shareableContentClass = NSClassFromString(@"SCShareableContent");
                Class contentFilterClass = NSClassFromString(@"SCContentFilter");
                Class streamConfigClass = NSClassFromString(@"SCStreamConfiguration");
                Class streamClass = NSClassFromString(@"SCStream");
                if (shareableContentClass == Nil || contentFilterClass == Nil ||
                    streamConfigClass == Nil || streamClass == Nil) {
                    return NULL;
                }

                __block SCShareableContent *shareableContent = nil;
                __block NSError *contentError = nil;
                dispatch_semaphore_t contentSem = dispatch_semaphore_create(0);

                // We capture the whole display via SCContentFilter(display:excludingWindows:[]),
                // so onScreenWindowsOnly:YES avoids enumerating off-screen window metadata.
                [shareableContentClass
                    getShareableContentExcludingDesktopWindows:NO
                                           onScreenWindowsOnly:YES
                                             completionHandler:^(
                                                 SCShareableContent *content,
                                                 NSError *error) {
                                                 shareableContent = content;
                                                 contentError = error;
                                                 dispatch_semaphore_signal(contentSem);
                                             }];

                dispatch_time_t contentTimeout =
                    dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC));
                if (dispatch_semaphore_wait(contentSem, contentTimeout) != 0) {
                    if (out_error_code != NULL) {
                        *out_error_code = SCRAP_SCK_ERR_CONTENT_TIMEOUT;
                    }
                    return NULL;
                }

                if (contentError != nil || shareableContent == nil) {
                    NSLog(@"[scrap/sck] getShareableContent failed: %@", contentError);
                    if (out_error_code != NULL) {
                        *out_error_code = SCRAP_SCK_ERR_CONTENT_FAILED;
                    }
                    return NULL;
                }

                SCDisplay *targetDisplay = nil;
                for (SCDisplay *disp in shareableContent.displays) {
                    if (disp.displayID == display_id) {
                        targetDisplay = disp;
                        break;
                    }
                }
                if (targetDisplay == nil) {
                    NSLog(@"[scrap/sck] SCDisplay not found for display_id=%u",
                          display_id);
                    if (out_error_code != NULL) {
                        *out_error_code = SCRAP_SCK_ERR_DISPLAY_NOT_FOUND;
                    }
                    return NULL;
                }

                SCContentFilter *filter =
                    [[contentFilterClass alloc] initWithDisplay:targetDisplay
                                               excludingWindows:@[]];

                SCStreamConfiguration *config = [[streamConfigClass alloc] init];
                config.width = width;
                config.height = height;
                config.pixelFormat = kCVPixelFormatType_32BGRA;
                config.showsCursor = show_cursor ? YES : NO;
                config.scalesToFit = scales_to_fit ? YES : NO;

                // Apple's documented SCStreamConfiguration.queueDepth range is 3..8.
                int32_t clampedDepth = queue_depth;
                if (clampedDepth < 3) {
                    clampedDepth = 3;
                } else if (clampedDepth > 8) {
                    clampedDepth = 8;
                }
                config.queueDepth = clampedDepth;

                if (min_frame_interval_sec > 0.0) {
                    config.minimumFrameInterval =
                        CMTimeMakeWithSeconds(min_frame_interval_sec, 1000000);
                }

                if (@available(macOS 13.0, *)) {
                    config.capturesAudio = NO;
                }

                dispatch_queue_attr_t queueAttr =
                    dispatch_queue_attr_make_with_qos_class(
                        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
                dispatch_queue_t sampleQueue =
                    dispatch_queue_create("com.rustdesk.scrap.sck", queueAttr);
                dispatch_queue_set_specific(sampleQueue, kScrapSckQueueKey,
                                            kScrapSckQueueKey, NULL);

                ScrapSckCapture *capture =
                    [[ScrapSckCapture alloc] initWithCallback:callback
                                                     userData:user_data
                                                  sampleQueue:sampleQueue
                                                expectedWidth:width
                                               expectedHeight:height];

                SCStream *stream = [[streamClass alloc] initWithFilter:filter
                                                         configuration:config
                                                              delegate:capture];
                capture.stream = stream;

                NSError *addOutputError = nil;
                BOOL added = [stream addStreamOutput:capture
                                                type:SCStreamOutputTypeScreen
                                  sampleHandlerQueue:sampleQueue
                                               error:&addOutputError];
                if (!added || addOutputError != nil) {
                    NSLog(@"[scrap/sck] addStreamOutput failed: %@", addOutputError);
                    if (out_error_code != NULL) {
                        *out_error_code = SCRAP_SCK_ERR_ADD_OUTPUT_FAILED;
                    }
                    return NULL;
                }

                __block NSError *startError = nil;
                dispatch_semaphore_t startSem = dispatch_semaphore_create(0);
                [stream startCaptureWithCompletionHandler:^(NSError *error) {
                    startError = error;
                    dispatch_semaphore_signal(startSem);
                }];

                dispatch_time_t startTimeout =
                    dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC));
                if (dispatch_semaphore_wait(startSem, startTimeout) != 0) {
                    atomic_store_explicit(&capture->_stopped, true,
                                          memory_order_release);
                    NSError *rmErr = nil;
                    [stream removeStreamOutput:capture
                                          type:SCStreamOutputTypeScreen
                                         error:&rmErr];
                    [stream stopCaptureWithCompletionHandler:^(NSError *err) {
                        (void)err;
                    }];
                    if (dispatch_get_specific(kScrapSckQueueKey) != kScrapSckQueueKey) {
                        dispatch_sync(sampleQueue, ^{
                        });
                    }
                    capture.callback = NULL;
                    capture.userData = NULL;
                    capture.stream = nil;
                    capture.sampleQueue = nil;
                    if (out_error_code != NULL) {
                        *out_error_code = SCRAP_SCK_ERR_START_TIMEOUT;
                    }
                    return NULL;
                }

                if (startError != nil) {
                    NSLog(@"[scrap/sck] startCapture failed: %@", startError);
                    atomic_store_explicit(&capture->_stopped, true,
                                          memory_order_release);
                    NSError *rmErr = nil;
                    [stream removeStreamOutput:capture
                                          type:SCStreamOutputTypeScreen
                                         error:&rmErr];
                    if (dispatch_get_specific(kScrapSckQueueKey) != kScrapSckQueueKey) {
                        dispatch_sync(sampleQueue, ^{
                        });
                    }
                    capture.callback = NULL;
                    capture.userData = NULL;
                    capture.stream = nil;
                    capture.sampleQueue = nil;
                    if (out_error_code != NULL) {
                        *out_error_code = SCRAP_SCK_ERR_START_FAILED;
                    }
                    return NULL;
                }

                if (out_error_code != NULL) {
                    *out_error_code = SCRAP_SCK_OK;
                }
                return (__bridge_retained void *)capture;
            }
        } @catch (NSException *exception) {
            NSLog(@"[scrap/sck] ObjC exception in scrap_sck_create: %@", exception);
            if (out_error_code != NULL) {
                *out_error_code = SCRAP_SCK_ERR_EXCEPTION;
            }
            return NULL;
        }
    }
#else
    (void)display_id;
    (void)width;
    (void)height;
    (void)queue_depth;
    (void)show_cursor;
    (void)scales_to_fit;
    (void)min_frame_interval_sec;
    (void)callback;
    (void)user_data;
#endif
    return NULL;
}

bool scrap_sck_has_errored(void *handle) {
    if (handle == NULL) {
        return true;
    }
#if SCRAP_HAS_SCK
    if (@available(macOS 12.3, *)) {
        ScrapSckCapture *capture = (__bridge ScrapSckCapture *)handle;
        return atomic_load_explicit(&capture->_streamErrored,
                                    memory_order_acquire);
    }
#endif
    return false;
}

void scrap_sck_stop_and_destroy(void *handle) {
    if (handle == NULL) {
        return;
    }

#if SCRAP_HAS_SCK
    @autoreleasepool {
        @try {
            if (@available(macOS 12.3, *)) {
                ScrapSckCapture *capture =
                    (__bridge_transfer ScrapSckCapture *)handle;
                atomic_store_explicit(&capture->_stopped, true, memory_order_release);

                SCStream *stream = capture.stream;
                if (stream != nil) {
                    if (!atomic_load_explicit(&capture->_streamErrored,
                                              memory_order_acquire)) {
                        dispatch_semaphore_t stopSem = dispatch_semaphore_create(0);
                        [stream stopCaptureWithCompletionHandler:^(NSError *error) {
                            (void)error;
                            dispatch_semaphore_signal(stopSem);
                        }];

                        dispatch_time_t stopTimeout =
                            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC));
                        if (dispatch_semaphore_wait(stopSem, stopTimeout) != 0) {
                            NSLog(@"[scrap/sck] stopCapture timed out after 3s");
                        }
                    }

                    NSError *removeErr = nil;
                    [stream removeStreamOutput:capture
                                          type:SCStreamOutputTypeScreen
                                         error:&removeErr];
                    capture.stream = nil;
                }

                // Drain any in-flight sample callback on sampleQueue so the caller
                // can safely free user_data immediately after this function returns.
                dispatch_queue_t queue = capture.sampleQueue;
                if (queue != nil &&
                    dispatch_get_specific(kScrapSckQueueKey) != kScrapSckQueueKey) {
                    dispatch_sync(queue, ^{
                    });
                }

                capture.callback = NULL;
                capture.userData = NULL;
                capture.sampleQueue = nil;
            } else {
                CFRelease(handle);
            }
        } @catch (NSException *exception) {
            NSLog(@"[scrap/sck] ObjC exception in scrap_sck_stop_and_destroy: %@",
                  exception);
        }
    }
#endif
}
