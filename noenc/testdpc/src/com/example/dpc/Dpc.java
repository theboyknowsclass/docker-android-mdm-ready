package com.example.dpc;

import android.app.admin.DevicePolicyManager;
import android.content.Context;
import android.util.Log;

class Dpc {
    static final String TAG = "TESTDPC";

    // 5 = ENCRYPTION_STATUS_ACTIVE_PER_USER (FBE), 1 = UNSUPPORTED, 0 = INACTIVE
    static void logEncryption(Context c) {
        DevicePolicyManager dpm = c.getSystemService(DevicePolicyManager.class);
        Log.i(TAG, "getStorageEncryptionStatus=" + dpm.getStorageEncryptionStatus());
    }
}
