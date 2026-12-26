// CPU and Neural Engine energy on macOS 27.
//
// On macOS 27 the IOReport "Energy Model" CPU and ANE counters stop advancing.
// The AppleCLPC driver keeps its own cumulative energy reports (nanojoules)
// and serves them without root, but does not list them among its channels, so
// each one has to be described by hand and requested by its ID.
//
// The IDs are undocumented and differ per chip. This table comes from macmon
// (https://github.com/vladkens/macmon, MIT), which extracts them from Apple's
// kernelcaches. An unknown chip or macOS release adds nothing.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <string.h>

#define CLPC_GROUP "CLPC"
#define CLPC_CPU_ENERGY "CPU Energy"
#define CLPC_ANE_ENERGY "ANE"
static const NSInteger kCLPCMacOSMajor = 27;
static const uint64_t kCLPCCPUEnergyIndex = 16;
static const uint64_t kCLPCANEEnergyIndex = 24;
// Simple integer report, power category, one element; unit: nanojoules.
static const uint64_t kCLPCReportType = 1ULL | (2ULL << 16) | (1ULL << 32);
static const uint64_t kCLPCNanojouleUnit = (3ULL << 56) | (118ULL << 32);

typedef struct { const char *bundle; uint32_t cpu; uint32_t ane; } CLPCDriver;

static const CLPCDriver kCLPCDrivers[] = {
    {"com.apple.driver.AppleT6000CLPCv3", 0x47479059, 0x9aaa17f8},
    {"com.apple.driver.AppleT6002CLPC", 0xb501816b, 0x14d5a574}, // M1 Ultra
    {"com.apple.driver.AppleT6020CLPC", 0xe301cd75, 0x7415fb0f},
    {"com.apple.driver.AppleT6022CLPC", 0x76f5fd21, 0x3c097307},
    {"com.apple.driver.AppleT6030CLPC", 0xbe03a01a, 0xb8990c38},
    {"com.apple.driver.AppleT6031CLPC", 0xd81e0084, 0x313a3be1},
    {"com.apple.driver.AppleT6032CLPC", 0xf4a21308, 0x63dc8e25},
    {"com.apple.driver.AppleT6041CLPC", 0x263cf1f0, 0x7849fb5c},
    {"com.apple.driver.AppleT6050CLPC", 0xd3ab60bb, 0x8c0f1c59}, // M5 Max
    {"com.apple.driver.AppleT6050dCLPC", 0x18b3010e, 0x188bd883},
    {"com.apple.driver.AppleT8103CLPCv3", 0x2cdd31f2, 0x0667fb81},
    {"com.apple.driver.AppleT8112CLPC", 0xb5435137, 0xea089c36}, // M2
    {"com.apple.driver.AppleT8122CLPC", 0x54b51c99, 0x960afe2f},
    {"com.apple.driver.AppleT8132CLPC", 0x4a854d94, 0x1ff4a9ec},
    {"com.apple.driver.AppleT8140CLPC", 0x9bf54436, 0x569d941b},
    {"com.apple.driver.AppleT8142CLPC", 0x43708744, 0xbc5efdf0}, // M5
    {"com.apple.driver.AppleT8152CLPC", 0x485d4bfc, 0x9380c6bb}, // M6
};

static NSDictionary *CLPCChannel(uint64_t driverID, uint64_t index, uint32_t key,
                                 NSString *name) {
    uint64_t reportID = (index << 32) | key;
    // Mutable: IOReport's getters cache derived fields in the descriptor.
    return [@{
        @"DriverID": @(driverID),
        @"DriverName": @"AppleCLPC",
        @"IOReportGroupName": @CLPC_GROUP,
        @"IOReportSubGroupName": @"Energy Counters",
        @"IOReportChannelInfo":
            [@{ @"IOReportChannelUnit": @(kCLPCNanojouleUnit) } mutableCopy],
        @"LegendChannel": @[ @(reportID), @(kCLPCReportType), name ],
    } mutableCopy];
}

// The CLPC energy channels of this machine; empty when the chip or macOS
// release is not in the table.
static NSArray<NSDictionary *> *CLPCEnergyChannels(void) {
    NSMutableArray<NSDictionary *> *channels = [NSMutableArray array];
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != kCLPCMacOSMajor) {
        return channels;
    }

    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLPC"),
                                     &iterator) != KERN_SUCCESS) {
        return channels;
    }

    io_object_t entry;
    while ((entry = IOIteratorNext(iterator)) != 0) {
        uint64_t driverID = 0;
        kern_return_t status = IORegistryEntryGetRegistryEntryID(entry, &driverID);
        id bundle = CFBridgingRelease(IORegistryEntryCreateCFProperty(
            entry, CFSTR("CFBundleIdentifier"), kCFAllocatorDefault, 0));
        IOObjectRelease(entry);
        if (status != KERN_SUCCESS || ![bundle isKindOfClass:NSString.class]) {
            continue;
        }

        for (size_t i = 0; i < sizeof(kCLPCDrivers) / sizeof(kCLPCDrivers[0]); i++) {
            if (strcmp([bundle UTF8String], kCLPCDrivers[i].bundle) != 0) { continue; }
            [channels addObject:CLPCChannel(driverID, kCLPCCPUEnergyIndex,
                                            kCLPCDrivers[i].cpu, @CLPC_CPU_ENERGY)];
            [channels addObject:CLPCChannel(driverID, kCLPCANEEnergyIndex,
                                            kCLPCDrivers[i].ane, @CLPC_ANE_ENERGY)];
        }
    }
    IOObjectRelease(iterator);
    return channels;
}
