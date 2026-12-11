package com.example.dpc;

import android.app.admin.DeviceAdminReceiver;
import android.app.admin.DevicePolicyManager;
import android.content.Context;
import android.content.Intent;
import android.util.Log;

public class AdminReceiver extends DeviceAdminReceiver {
    @Override
    public void onEnabled(Context c, Intent i) {
        Log.i(Dpc.TAG, "onEnabled");
        Dpc.logEncryption(c);
    }

    @Override
    public void onProfileProvisioningComplete(Context c, Intent i) {
        Log.i(Dpc.TAG, "provisioning complete");
        Dpc.logEncryption(c);
    }
}
