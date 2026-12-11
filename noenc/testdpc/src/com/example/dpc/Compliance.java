package com.example.dpc;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;

public class Compliance extends Activity {
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        Log.i(Dpc.TAG, "ADMIN_POLICY_COMPLIANCE -> ok");
        Dpc.logEncryption(this);
        setResult(RESULT_OK);
        finish();
    }
}
