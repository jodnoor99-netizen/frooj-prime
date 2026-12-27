package iq.froojprime.orders;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.util.Base64;
import android.view.WindowManager;
import android.webkit.*;
import com.sunmi.peripheral.printer.*;

/** يفتح صفحة طلبات المطعم ويطبع الوصل على طابعة Sunmi الداخلية مباشرة. */
public class MainActivity extends Activity {
    static final String HOST = "frooj-prime.jod-noor99.workers.dev";
    static final String HOME = "https://" + HOST + "/kitchen";
    private WebView web;
    private volatile SunmiPrinterService printer;
    private ValueCallback<Uri[]> chooser;

    private final InnerPrinterCallback link = new InnerPrinterCallback() {
        @Override protected void onConnected(SunmiPrinterService s) { printer = s; }
        @Override protected void onDisconnected() { printer = null; }
    };

    private boolean bind() {
        try { return InnerPrinterManager.getInstance().bindService(getApplicationContext(), link); } catch (Exception e) { return false; }
    }

    /** ترجع نص فارغ إذا نجح الإرسال، وإلا سبب المشكلة. */
    class Bridge {
        @JavascriptInterface public String print(String b64) {
            SunmiPrinterService p = printer;
            if (p == null) {
                boolean ok = bind();
                for (int i = 0; ok && i < 15 && (p = printer) == null; i++) try { Thread.sleep(200); } catch (InterruptedException e) { break; }
            }
            if (p == null) return "ما لقينا طابعة الجهاز. أعد تشغيل الجهاز وجرّب.";
            try {
                int s = p.updatePrinterState();
                if (s == 4) return "ماكو ورق بالطابعة.";
                if (s == 5) return "الطابعة حارة. انتظر دقيقة.";
                if (s == 6) return "غطاء الطابعة مفتوح.";
                p.sendRAWData(Base64.decode(b64, Base64.DEFAULT), null);
                return "";
            } catch (Exception e) { printer = null; return "صار خلل بالطابعة: " + e.getMessage(); }
        }
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        bind();
        web = new WebView(this);
        setContentView(web);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setMediaPlaybackRequiresUserGesture(false);
        s.setTextZoom(100);
        web.addJavascriptInterface(new Bridge(), "Frooj");
        web.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) {
                Uri u = r.getUrl();
                if ("https".equals(u.getScheme()) && HOST.equals(u.getHost())) return false;
                String c = String.valueOf(u.getScheme());
                if (c.equals("tel") || c.equals("https")) try { startActivity(new Intent(c.equals("tel") ? Intent.ACTION_DIAL : Intent.ACTION_VIEW, u)); } catch (Exception ignored) { }
                return true;
            }
            @Override public void onReceivedError(WebView v, WebResourceRequest r, WebResourceError e) {
                if (!r.isForMainFrame()) return;
                v.loadDataWithBaseURL(null, "<meta name=viewport content='width=device-width'><body dir=rtl style='font:20px sans-serif;text-align:center;padding:40px 16px'><p>ماكو إنترنت. راح نجرّب مرة ثانية وحدنا.</p></body>", "text/html", "utf-8", null);
                v.postDelayed(() -> v.loadUrl(HOME), 5000);
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onShowFileChooser(WebView v, ValueCallback<Uri[]> cb, FileChooserParams p) {
                if (chooser != null) chooser.onReceiveValue(null);
                chooser = cb;
                try { startActivityForResult(p.createIntent(), 1); return true; } catch (Exception e) { chooser = null; return false; }
            }
        });
        web.loadUrl(HOME);
    }

    @Override protected void onActivityResult(int q, int r, Intent d) {
        super.onActivityResult(q, r, d);
        if (q == 1 && chooser != null) { chooser.onReceiveValue(WebChromeClient.FileChooserParams.parseResult(r, d)); chooser = null; }
    }

    @Override public void onBackPressed() {
        String u = web.getUrl();
        if (u != null && !u.startsWith(HOME)) web.loadUrl(HOME); else moveTaskToBack(true);
    }

    @Override protected void onDestroy() {
        try { InnerPrinterManager.getInstance().unBindService(getApplicationContext(), link); } catch (Exception ignored) { }
        web.destroy();
        super.onDestroy();
    }
}
