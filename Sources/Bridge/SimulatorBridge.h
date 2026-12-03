#import <Foundation/Foundation.h>
#include "SharedMemory.h"

@protocol RexDisplayUpdates <NSObject>
- (void)registerCallbackWithUUID:(NSUUID *)token damageRectanglesCallback:(void (^)(NSArray *))callback;
- (void)unregisterDamageRectanglesCallbackWithUUID:(NSUUID *)token;
@end

// A CoreSimulator display is a forwarding proxy. An unavailable service can
// raise an Objective-C exception even after advertising the selector.
static inline BOOL startDisplayUpdates(id port, NSUUID *token, void (^changed)(void)) {
    id<RexDisplayUpdates> display = port;
    @try {
        if (![display respondsToSelector:@selector(registerCallbackWithUUID:damageRectanglesCallback:)] ||
            ![display respondsToSelector:@selector(unregisterDamageRectanglesCallbackWithUUID:)]) return NO;
        [display registerCallbackWithUUID:token damageRectanglesCallback:^(NSArray *rectangles) { changed(); }];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

static inline void stopDisplayUpdates(id port, NSUUID *token) {
    id<RexDisplayUpdates> display = port;
    @try {
        [display unregisterDamageRectanglesCallbackWithUUID:token];
    } @catch (NSException *exception) {
        // The simulator may have disconnected before teardown.
    }
}

#import <xpc/xpc.h>
#import <dlfcn.h>

@protocol RexSimulatorServiceLookup <NSObject>
- (mach_port_t)lookup:(NSString *)service error:(NSError **)error;
@end

// Resolve the Mach service inside the selected simulator's bootstrap namespace.
static inline xpc_connection_t rexSimulatorConnection(id device, NSString *service) {
    typedef xpc_endpoint_t (*MakeEndpoint)(mach_port_t) __attribute__((ns_returns_retained));
    MakeEndpoint endpointForPort = (MakeEndpoint)dlsym(RTLD_DEFAULT, "xpc_endpoint_create_mach_port_4sim");
    void (*enableSimulatorPeer)(xpc_connection_t) = dlsym(RTLD_DEFAULT, "xpc_connection_enable_sim2host_4sim");
    if (!endpointForPort || !enableSimulatorPeer || ![device respondsToSelector:@selector(lookup:error:)]) return nil;
    mach_port_t port = [(id<RexSimulatorServiceLookup>)device lookup:service error:NULL];
    if (!MACH_PORT_VALID(port)) return nil;
    xpc_endpoint_t endpoint = endpointForPort(port);
    if (!endpoint) return nil;
    xpc_connection_t connection = xpc_connection_create_from_endpoint(endpoint);
    if (connection) enableSimulatorPeer(connection);
    return connection;
}

// Xcode 26 Simulator sends a GraphicsServices device-orientation event to SpringBoard.
static inline BOOL rexSendOrientation(id device, uint32_t orientation) {
    if (orientation < 1 || orientation > 4 || ![device respondsToSelector:@selector(lookup:error:)]) return NO;
    mach_port_t port = [(id<RexSimulatorServiceLookup>)device lookup:@"PurpleWorkspacePort" error:NULL];
    if (!MACH_PORT_VALID(port)) return NO;

    struct {
        mach_msg_header_t header;
        uint32_t eventType;
        uint32_t eventFields[11];
        uint32_t payloadSize;
        uint32_t orientation;
        uint8_t reserved[28];
    } message = {0};
    message.header.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
    message.header.msgh_size = sizeof(message);
    message.header.msgh_remote_port = port;
    message.header.msgh_id = 123;
    message.eventType = 50 | (1 << 17); // Orientation change routed to the workspace.
    message.payloadSize = sizeof(orientation);
    message.orientation = orientation;
    kern_return_t result = mach_msg(&message.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT,
                                    sizeof(message), 0, MACH_PORT_NULL, 250, MACH_PORT_NULL);
    mach_port_deallocate(mach_task_self(), port);
    return result == MACH_MSG_SUCCESS;
}
