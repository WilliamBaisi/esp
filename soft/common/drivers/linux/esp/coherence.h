/*
 * Copyright (c) 2011-2026 Columbia University, System Level Design Group
 * SPDX-License-Identifier: Apache-2.0
 */

#ifndef ESP_LINUX_COHERENCE_H
#define ESP_LINUX_COHERENCE_H

#include <esp.h>

static inline enum accelerator_coherence esp_select_coherence(unsigned int requested,
    unsigned int footprint, unsigned int reuse_factor, size_t l2_size, size_t llc_bank_size)
{
    if (requested != ACC_COH_AUTO) return requested;
    if (footprint < l2_size) return reuse_factor > 1 ? ACC_COH_FULL : ACC_COH_RECALL;
    if (footprint < llc_bank_size) return ACC_COH_RECALL;
    return ACC_COH_NONE;
}

static inline bool esp_get_p2p_mode(struct esp_p2p_mode *query, unsigned int yx,
                                    size_t l2_size, size_t llc_bank_size)
{
    static const unsigned int l2_rows[SOC_ROWS] = SOC_ACC_L2_ROWS;
    unsigned int x = (yx >> YX_SHIFT_X) & YX_MASK_YX;
    unsigned int y = (yx >> YX_SHIFT_Y) & YX_MASK_YX;
    enum accelerator_coherence mode;

    if (y >= SOC_ROWS || x >= SOC_COLS) return false;
    mode = esp_select_coherence(query->requested, query->footprint, query->reuse_factor,
                                l2_size, llc_bank_size);
    if (!SOC_COHERENCE) mode = ACC_COH_NONE;
    else if (mode == ACC_COH_FULL && !(l2_rows[y] & (1U << x))) mode = ACC_COH_RECALL;
    query->effective = mode;
    return true;
}

#endif
