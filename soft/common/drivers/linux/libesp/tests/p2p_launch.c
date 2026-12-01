/*
 * Copyright (c) 2011-2026 Columbia University, System Level Design Group
 * SPDX-License-Identifier: Apache-2.0
 */
#include <errno.h>
#include <stdarg.h>
#include "libesp.h"
#include "../../esp/coherence.h"

#define TEST_IOC_ACCESS _IOW('S', 0, struct esp_access)

static char *const names[] = {"acc.1", "acc.10", "acc.2", "acc.3"};
static struct esp_access access_cfg[4];
static esp_thread_info_t devices[4];
static unsigned cache_mask;
static bool old_driver;

int __wrap_open(const char *path, int flags, ...)
{
    unsigned i;
    for (i = 0; i < ARRAY_SIZE(names); i++)
        if (!strcmp(path + strlen("/dev/"), names[i])) return 100 + i;
    abort();
}

int __wrap_close(int fd) { return 0; }

int __wrap_ioctl(int fd, unsigned long op, ...)
{
    unsigned index = fd - 100;
    va_list args;
    assert(index < ARRAY_SIZE(names));
    va_start(args, op);
    if (op == ESP_IOC_P2P_MODE) {
        struct esp_p2p_mode *q = va_arg(args, struct esp_p2p_mode *);
        unsigned int has_l2 = (cache_mask >> index) & 1;
        unsigned int y = (index % 2) ^ has_l2;
        /* The generated board has private caches where x and y differ in parity. */
        unsigned int yx = (y << YX_SHIFT_Y) | index;
        printf("QUERY %s\n", names[index]);
        va_end(args);
        if (old_driver) {
            errno = ENOTTY;
            return -1;
        }
        assert(esp_get_p2p_mode(q, yx, 32, 128));
        printf("MODE %s %u\n", names[index], q->effective);
        return 0;
    }
    assert(op == (unsigned long)(int)TEST_IOC_ACCESS);
    assert(access_cfg[index].run);
    assert(va_arg(args, struct esp_access *) == &access_cfg[index]);
    va_end(args);
    printf("START %s %u\n", names[index], access_cfg[index].coherence);
    return 0;
}

/* Only the contiguous buffer allocator and device file operations are simulated. */
void *contig_alloc(unsigned long size, contig_handle_t *handle)
{
    static struct contig_handle_struct dummy;
    *handle = &dummy;
    return &dummy;
}
void contig_free(contig_handle_t handle) {}
contig_khandle_t contig_to_khandle(contig_handle_t handle) { return NULL; }
int contig_to_most_allocated(contig_handle_t handle) { return 0; }

static void static_peer(unsigned sink, unsigned src)
{
    struct esp_access *desc = &access_cfg[sink];
    strcpy(desc->p2p_srcs[desc->p2p_nsrcs++], names[src]);
    access_cfg[src].p2p_store = 1;
}

int main(int argc, char **argv)
{
    unsigned i, count = 2;
    void *buf = esp_alloc(64);
    const char *scenario;
    assert(argc == 9);
    scenario = argv[1];
    cache_mask = atoi(argv[2]);
    for (i = 0; i < ARRAY_SIZE(devices); i++) {
        devices[i] = (esp_thread_info_t){.run = true, .hw_buf = buf, .devname = names[i],
            .ioctl_req = TEST_IOC_ACCESS, .esp_desc = &access_cfg[i]};
    }
    for (i = 0; i < 2; i++) {
        access_cfg[i].coherence = atoi(argv[3 + 3 * i]);
        access_cfg[i].footprint = atoi(argv[4 + 3 * i]);
        access_cfg[i].reuse_factor = atoi(argv[5 + 3 * i]);
    }
    if (!strcmp(scenario, "dynamic")) {
        for (i = 0; i < count; i++) {
            access_cfg[i].ndev_yx_table = 2;
            strcpy(access_cfg[i].acc_yx_table[0], names[i]);
            strcpy(access_cfg[i].acc_yx_table[1], names[1 - i]);
        }
    } else if (!strcmp(scenario, "parallel")) {
        esp_thread_info_t *groups[] = {&devices[0], &devices[1]};
        unsigned lengths[] = {1, 1};
        static_peer(1, 0);
        esp_run_parallel(groups, 2, lengths);
        return 0;
    } else if (!strcmp(scenario, "pipelines")) {
        count = 4;
        static_peer(1, 0);
        static_peer(3, 2);
        access_cfg[2].coherence = ACC_COH_LLC;
        access_cfg[3].coherence = ACC_COH_RECALL;
    } else if (!strcmp(scenario, "multicast")) {
        count = 3;
        static_peer(1, 0);
        static_peer(2, 0);
        access_cfg[0].p2p_mcast_dests = 2;
        access_cfg[2].coherence = ACC_COH_LLC;
    } else if (!strcmp(scenario, "external")) {
        static_peer(1, 0);
        devices[0].run = false;
        devices[0].devname = NULL;
        devices[0].esp_desc = NULL;
    } else if (!strcmp(scenario, "count")) {
        access_cfg[1].ndev_yx_table = ARRAY_SIZE(access_cfg[1].acc_yx_table) + 1;
    } else if (!strcmp(scenario, "bad-name")) {
        static_peer(1, 0);
        memset(access_cfg[1].p2p_srcs[0], 'x', ESP_DEVNAME_LEN);
    } else if (strcmp(scenario, "memory")) {
        old_driver = !strcmp(scenario, "old");
        /* Reverse which prefix-sharing name is the source. */
        if (!strcmp(scenario, "reverse")) static_peer(0, 1);
        else static_peer(1, 0);
    }
    esp_run(devices, count);
    esp_free(buf);
    return 0;
}
