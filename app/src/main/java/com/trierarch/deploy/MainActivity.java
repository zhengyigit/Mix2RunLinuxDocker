package com.trierarch.deploy;

import android.app.Activity;
import android.app.AlertDialog;
import android.text.InputFilter;
import android.os.AsyncTask;
import android.os.Build;
import android.os.Bundle;
import android.os.FileObserver;
import android.view.View;
import android.view.Window;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import org.tukaani.xz.XZInputStream;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;

public class MainActivity extends Activity {

    private View deployModule;
    private View monitorModule;
    private TextView tvLog;
    private ScrollView logScroll;
    private TextView tvRootfs;
    private TextView tvMonitor;
    private View statusDot;
    private Button btnDeploy;
    private Button btnClear;
    private Button btnToggle;
    private Button btnChangePwd;
    private final StringBuilder logBuilder = new StringBuilder();

    private static final String DEPLOY_DIR = "/data/local/tmp/trierarch-deploy";
    private static final String SCRIPTS = DEPLOY_DIR + "/scripts";
    private static final String CHROOT = "/data/local/linux/debian";
    private static final String STATUS_FILE = "/data/local/tmp/linux-status";

    // 事件驱动监视器：inotify 监听状态文件，dockerd 被外界杀死时由 shell wait 唤醒后写文件
    private FileObserver statusObserver;
    private boolean running = false;

    // 清华 LXC images：裸 Debian 13 (trixie) arm64 rootfs
    private static final String ROOTFS_URL =
        "https://mirrors.tuna.tsinghua.edu.cn/lxc-images/images/debian/trixie/arm64/default/20261218_05%3A24/rootfs.tar.xz";
    private static final String ROOTFS_SHA256 =
        "10c05f2f4778f4735adda1e3d82a8e36f8e50cf75754a75d08b268f3f20b22b1";

    private File cacheDir() { return new File(getFilesDir(), "rootfs"); }
    private File xzFile() { return new File(cacheDir(), "rootfs.tar.xz"); }
    private File tarFile() { return new File(cacheDir(), "rootfs.tar"); }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);

        // 状态栏适配：浅色背景 + 深色图标（API 23+），避免白字与浅色页面重合
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Window w = getWindow();
            w.setStatusBarColor(0xFFF5F6F8);
            w.getDecorView().setSystemUiVisibility(
                    w.getDecorView().getSystemUiVisibility() | View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR);
        }

        deployModule = findViewById(R.id.deployModule);
        monitorModule = findViewById(R.id.monitorModule);
        tvLog = findViewById(R.id.tvLog);
        logScroll = findViewById(R.id.logScroll);
        tvRootfs = findViewById(R.id.tvRootfs);
        tvMonitor = findViewById(R.id.tvMonitor);
        statusDot = findViewById(R.id.statusDot);
        btnDeploy = findViewById(R.id.btnDeploy);
        btnClear = findViewById(R.id.btnClear);
        btnToggle = findViewById(R.id.btnToggle);
        btnChangePwd = findViewById(R.id.btnChangePwd);

        btnDeploy.setOnClickListener(v -> onDeployClicked());
        btnClear.setOnClickListener(v -> { logBuilder.setLength(0); tvLog.setText("日志已清空"); });
        btnToggle.setOnClickListener(v -> onToggleClicked());
        btnChangePwd.setOnClickListener(v -> onChangePwdClicked());

        if (isDeployed()) {
            showMonitorModule();
        } else {
            showDeployModule();
        }
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        if (statusObserver != null) { statusObserver.stopWatching(); statusObserver = null; }
    }

    private boolean isDeployed() {
        return suOut("test -x " + CHROOT + "/bin/bash && echo 1").trim().equals("1");
    }

    private void showDeployModule() {
        deployModule.setVisibility(View.VISIBLE);
        monitorModule.setVisibility(View.GONE);
        updateRootfsLabel();
    }

    private void showMonitorModule() {
        deployModule.setVisibility(View.GONE);
        monitorModule.setVisibility(View.VISIBLE);
        // 释放脚本（含新增的 linux-supervise.sh）+ 清理残留
        new AsyncTask<Void, Void, Void>() {
            @Override protected Void doInBackground(Void... voids) {
                try { releaseAssets(); } catch (Exception ignored) {}
                cleanupTempFiles();
                return null;
            }
            @Override protected void onPostExecute(Void v) { startEventMonitor(); }
        }.execute();
    }

    private void updateRootfsLabel() {
        if (isRootfsReady()) {
            tvRootfs.setText("rootfs 已就绪 (" + tarFile().length() / 1048576 + " MB) · 点「开始部署」继续");
        } else {
            tvRootfs.setText("点「开始部署」自动从清华镜像源下载 rootfs 并安装 Docker / SSH");
        }
    }

    /* ==================== 部署模块 ==================== */

    private void onDeployClicked() {
        new AsyncTask<Void, Void, Boolean>() {
            @Override protected void onPreExecute() {
                appendLog(">>> 检测 root 权限...");
                btnDeploy.setEnabled(false);
            }
            @Override protected Boolean doInBackground(Void... voids) { return hasRoot(); }
            @Override protected void onPostExecute(Boolean hasRoot) {
                if (!hasRoot) {
                    btnDeploy.setEnabled(true);
                    showDialog("需要 Root 权限", "请先在 Magisk 中授权本应用 root 权限，再重试。",
                            null, null, "知道了", null);
                    appendLog(">>> 无 root 权限，部署已中止");
                    return;
                }
                appendLog(">>> root 权限 OK，开始部署");
                new DeployTask().execute();
            }
        }.execute();
    }

    private class DeployTask extends AsyncTask<Void, String, Integer> {
        @Override protected void onProgressUpdate(String... values) { appendLog(values[0]); }
        @Override protected Integer doInBackground(Void... voids) {
            try {
                if (!isRootfsReady()) {
                    publishProgress(">>> 本地无 rootfs，从镜像源下载...");
                    Integer dl = new DownloadTask(false).doInBackground();
                    if (dl == null || dl != 0) {
                        publishProgress(">>> rootfs 下载失败，部署中止");
                        return -2;
                    }
                } else {
                    publishProgress(">>> 使用已缓存的 rootfs.tar");
                }

                publishProgress(">>> 释放脚本资产...");
                releaseAssets();

                String cmd = "nsenter -t 1 -m -- sh " + SCRIPTS + "/deploy.sh " + SCRIPTS + " " + tarFile().getAbsolutePath();
                publishProgress(">>> 执行部署脚本（约 1-3 分钟）...");
                Process p = Runtime.getRuntime().exec(new String[]{"su", "-c", cmd});
                BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()));
                BufferedReader e = new BufferedReader(new InputStreamReader(p.getErrorStream()));
                String line;
                while ((line = r.readLine()) != null) publishProgress(line);
                while ((line = e.readLine()) != null) publishProgress("[err] " + line);
                int rc = p.waitFor();
                publishProgress(">>> 部署脚本退出码: " + rc);
                return rc;
            } catch (Exception ex) {
                publishProgress(">>> 异常: " + ex.getMessage());
                return -1;
            }
        }
        @Override protected void onPostExecute(Integer rc) {
            btnDeploy.setEnabled(true);
            if (rc == 0) {
                appendLog(">>> 部署完成，清理临时文件（释放空间）...");
                long freed = cleanupTempFiles();
                appendLog(">>> 已清理临时文件，释放约 " + (freed / 1048576) + " MB");
                appendLog(">>> 部署完成，切换到监控模块");
                showMonitorModule();
            } else {
                appendLog(">>> 部署未完成（退出码 " + rc + "）· 请查看日志排查");
                updateRootfsLabel();
            }
        }
    }

    private class DownloadTask extends AsyncTask<Void, String, Integer> {
        private final boolean force;
        DownloadTask(boolean force) { this.force = force; }
        @Override protected void onProgressUpdate(String... values) {
            appendLog(values[0]);
            if (values.length > 1) tvRootfs.setText(values[1]);
        }
        @Override protected Integer doInBackground(Void... voids) {
            File xz = xzFile();
            File tar = tarFile();
            cacheDir().mkdirs();
            try {
                if (force) {
                    if (xz.exists()) xz.delete();
                    if (tar.exists()) tar.delete();
                }
                if (tar.exists() && tar.length() > 100000000L) {
                    publishProgress(">>> 已缓存 rootfs.tar，跳过下载", "rootfs 已就绪");
                    return 0;
                }

                publishProgress(">>> 连接清华镜像源（curl）...", "下载中 0%");
                String[] curlCmd = new String[]{
                    "curl", "-fL", "--retry", "3", "--retry-delay", "2",
                    "--max-time", "300", "-o", xz.getAbsolutePath(), ROOTFS_URL
                };
                Process curl = Runtime.getRuntime().exec(curlCmd);
                final long EXPECT = 90378444L;
                int lastPct = -1;
                while (curl.isAlive()) {
                    long sz = xz.exists() ? xz.length() : 0;
                    int pct = EXPECT > 0 ? (int) (sz * 100 / EXPECT) : 0;
                    if (pct != lastPct) {
                        lastPct = pct;
                        publishProgress(">>> 下载 " + pct + "% (" + sz / 1048576 + " MB)", "下载中 " + pct + "%");
                    }
                    try { Thread.sleep(400); } catch (InterruptedException ignored) {}
                }
                int curlRc = curl.exitValue();
                if (curlRc != 0 || !xz.exists() || xz.length() < 1000000L) {
                    publishProgress(">>> curl 下载失败 rc=" + curlRc, "下载失败");
                    return -1;
                }
                publishProgress(">>> 下载完成，校验 SHA256...", "校验中");
                String sha = sha256(xz);
                if (!ROOTFS_SHA256.equalsIgnoreCase(sha)) {
                    publishProgress(">>> SHA256 不匹配！期望 " + ROOTFS_SHA256 + " 实际 " + sha, "校验失败");
                    return -2;
                }
                publishProgress(">>> SHA256 校验通过，解压 rootfs...", "解压中");
                try (XZInputStream xzin = new XZInputStream(new FileInputStream(xz));
                     OutputStream tarOut = new FileOutputStream(tar)) {
                    byte[] b = new byte[65536];
                    int m; long written = 0; int lastP = -1;
                    while ((m = xzin.read(b)) > 0) {
                        tarOut.write(b, 0, m);
                        written += m;
                        int p = (int) (written / 1048576 / 4);
                        if (p != lastP) { lastP = p; publishProgress(">>> 解压 " + written / 1048576 + " MB", "解压中 " + written / 1048576 + " MB"); }
                    }
                }
                publishProgress(">>> rootfs 就绪 (" + tar.length() / 1048576 + " MB)", "rootfs 已就绪");
                return 0;
            } catch (Exception ex) {
                publishProgress(">>> 下载/解压异常: " + ex.getMessage(), "下载失败");
                return -1;
            }
        }
        @Override protected void onPostExecute(Integer rc) {
            btnDeploy.setEnabled(true);
            updateRootfsLabel();
        }
    }

    /* ==================== 监控模块：纯事件驱动，无轮询 ==================== */

    /** 初始化事件监听：先做一次一次性状态对账（非轮询），再注册 inotify 监听 */
    private void startEventMonitor() {
        new AsyncTask<Void, Void, Void>() {
            @Override protected Void doInBackground(Void... voids) {
                // 一次性对账：把真实状态写入状态文件，作为监视器基准
                suOut("if pgrep -x dockerd >/dev/null 2>&1; then printf 'running\\n' > " + STATUS_FILE +
                    "; else printf 'stopped\\n' > " + STATUS_FILE + "; fi; chmod 666 " + STATUS_FILE);
                return null;
            }
            @Override protected void onPostExecute(Void v) {
                registerStatusObserver();
                updateMonitorUI();
            }
        }.execute();
    }

    /** inotify 监听状态文件：shell wait 唤醒后写文件 → 这里收到事件 → 更新 UI（零轮询） */
    private void registerStatusObserver() {
        if (statusObserver != null) statusObserver.stopWatching();
        try {
            statusObserver = new FileObserver(STATUS_FILE,
                    FileObserver.CLOSE_WRITE | FileObserver.MODIFY) {
                @Override public void onEvent(int event, String path) {
                    runOnUiThread(() -> updateMonitorUI());
                }
            };
            statusObserver.startWatching();
        } catch (Exception e) {
            statusObserver = null;
        }
    }

    /** 读取状态文件 + 基础信息，刷新监控 UI（仅在事件/操作时调用，绝不定时轮询） */
    private void updateMonitorUI() {
        new AsyncTask<Void, Void, String>() {
            boolean isRunning;
            @Override protected String doInBackground(Void... voids) {
                String state = readFile(STATUS_FILE).trim();
                isRunning = state.contains("running");
                // 双保险：状态文件缺失时按真实进程判断（一次性，非轮询）
                if (readFile(STATUS_FILE).isEmpty()) {
                    isRunning = suOut("pgrep -x dockerd >/dev/null 2>&1 && echo 1 || echo 0").trim().equals("1");
                }
                String ip = suOut("ip -4 addr show wlan0 2>/dev/null | awk '/inet /{split($2,a,\"/\"); print a[1]; exit}'").trim();
                if (ip.isEmpty()) ip = suOut("getprop dhcp.wlan0.ipaddress").trim();
                if (ip.isEmpty()) ip = "未连接 WiFi";
                StringBuilder sb = new StringBuilder();
                sb.append("User：root\n");
                sb.append("Linux：").append(isRunning ? "运行中" : "已停止").append("\n");
                sb.append("Docker：").append(isRunning ? "运行中" : "已停止").append("\n");
                sb.append("SSH：").append(ip).append(":2222");
                return sb.toString();
            }
            @Override protected void onPostExecute(String s) {
                running = isRunning;
                tvMonitor.setText(s);
                btnToggle.setText(isRunning ? "关闭 Linux" : "启动 Linux");
                statusDot.setBackgroundResource(isRunning ? R.drawable.dot_running : R.drawable.dot_stopped);
            }
        }.execute();
    }

    /** 单一按钮：运行中→弹框确认后关闭；已停止→直接启动 */
    private void onToggleClicked() {
        if (running) {
            showDialog("关闭 Linux", "将停止 Docker 和 SSH，确定继续？", null, "取消", "关闭",
                    v -> new OperateTask("关闭 Linux", "stop-linux.sh").execute());
        } else {
            new OperateTask("启动 Linux", "start-linux.sh").execute();
        }
    }

    /** 统一圆角弹框。inputDefault 为 null 不显示输入框；negativeText 为 null 不显示取消按钮；onPositive 回调输入框内容 */
    private void showDialog(String title, String msg, String inputDefault, String negativeText,
                            String positiveText, DialogPositive onPositive) {
        View v = getLayoutInflater().inflate(R.layout.dialog_view, null);
        TextView tvTitle = v.findViewById(R.id.dlg_title);
        TextView tvMsg = v.findViewById(R.id.dlg_msg);
        EditText input = v.findViewById(R.id.dlg_input);
        Button btnNeg = v.findViewById(R.id.dlg_negative);
        Button btnPos = v.findViewById(R.id.dlg_positive);

        tvTitle.setText(title);
        tvMsg.setText(msg);
        if (inputDefault == null) {
            input.setVisibility(View.GONE);
        } else {
            input.setVisibility(View.VISIBLE);
            // 密码只允许 ASCII 可见字符，中文等非 ASCII 输入直接拒绝
            input.setFilters(new InputFilter[]{ (src, ss, se, dst, ds, de) -> {
                for (int i = ss; i < se; i++) {
                    char c = src.charAt(i);
                    if (c < 32 || c > 126) return "";
                }
                return null;
            }});
            input.setText(inputDefault);
            input.setSelection(inputDefault.length());
        }
        if (negativeText == null) {
            btnNeg.setVisibility(View.GONE);
        } else {
            btnNeg.setText(negativeText);
        }
        btnPos.setText(positiveText);

        final AlertDialog dlg = new AlertDialog.Builder(this, R.style.AppDialog)
                .setView(v)
                .create();
        btnNeg.setOnClickListener(x -> dlg.dismiss());
        btnPos.setOnClickListener(x -> {
            String val = input.getVisibility() == View.VISIBLE
                    ? input.getText().toString().trim() : "";
            dlg.dismiss();
            if (onPositive != null) onPositive.onConfirm(val);
        });
        dlg.show();
    }

    private interface DialogPositive {
        void onConfirm(String input);
    }

    /** 修改主机密码：先读取当前密码填入输入框，用户直接编辑后写回 */
    private void onChangePwdClicked() {
        new ReadPwdTask().execute();
    }

    /** 读取当前主机密码并弹出编辑框（密码明文来自 ssh-passwd.sh get） */
    private class ReadPwdTask extends AsyncTask<Void, Void, String> {
        @Override protected String doInBackground(Void... voids) {
            if (!hasRoot()) return null;
            return suOut("nsenter -t 1 -m -- sh " + SCRIPTS + "/ssh-passwd.sh get").trim();
        }
        @Override protected void onPostExecute(String cur) {
            if (cur == null) {
                Toast.makeText(MainActivity.this, "请先授权 root", Toast.LENGTH_SHORT).show();
                return;
            }
            if (cur.isEmpty()) cur = "123456";
            showDialog("修改主机密码", "当前密码，直接修改即可：", cur, "取消", "保存", pwd -> {
                if (pwd.isEmpty()) {
                    Toast.makeText(MainActivity.this, "密码不能为空", Toast.LENGTH_SHORT).show();
                    return;
                }
                new ChangePwdTask().execute(pwd);
            });
        }
    }

    private class ChangePwdTask extends AsyncTask<String, Void, Boolean> {
        @Override protected Boolean doInBackground(String... params) {
            if (!hasRoot()) return false;
            String pwd = params[0];
            // 转义单引号，避免 shell 注入/语法错误
            String safe = pwd.replace("'", "'\\''");
            suOut("nsenter -t 1 -m -- sh " + SCRIPTS + "/ssh-passwd.sh set '" + safe + "'");
            return true;
        }
        @Override protected void onPostExecute(Boolean ok) {
            if (ok) Toast.makeText(MainActivity.this, "主机密码已修改", Toast.LENGTH_SHORT).show();
            else Toast.makeText(MainActivity.this, "请先授权 root", Toast.LENGTH_SHORT).show();
        }
    }

    private class OperateTask extends AsyncTask<Void, Void, Boolean> {
        private final String label;
        private final String script;
        OperateTask(String label, String script) { this.label = label; this.script = script; }
        @Override protected void onPreExecute() {
            btnToggle.setEnabled(false);
            tvMonitor.setText("正在" + label + "…");
        }
        @Override protected Boolean doInBackground(Void... voids) {
            if (!hasRoot()) return false;
            suOut("nsenter -t 1 -m -- sh " + SCRIPTS + "/" + script);
            return true;
        }
        @Override protected void onPostExecute(Boolean ok) {
            btnToggle.setEnabled(true);
            if (!ok) Toast.makeText(MainActivity.this, "请先授权 root", Toast.LENGTH_SHORT).show();
            // 操作后主动对账一次（事件触发，非轮询）；后续变化由 FileObserver 捕获
            updateMonitorUI();
        }
    }

    /* ==================== 通用工具 ==================== */

    private String readFile(String path) {
        StringBuilder sb = new StringBuilder();
        try (BufferedReader r = new BufferedReader(new InputStreamReader(new FileInputStream(path)))) {
            String line;
            while ((line = r.readLine()) != null) sb.append(line).append("\n");
        } catch (Exception ignored) {}
        return sb.toString();
    }

    private boolean hasRoot() {
        try {
            Process p = Runtime.getRuntime().exec(new String[]{"su", "-c", "id -u"});
            BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()));
            String line = r.readLine();
            int rc = p.waitFor();
            return rc == 0 && line != null && line.trim().equals("0");
        } catch (Exception e) {
            return false;
        }
    }

    private boolean isRootfsReady() {
        File tar = tarFile();
        return tar.exists() && tar.length() > 100000000L;
    }

    private long cleanupTempFiles() {
        long freed = 0;
        File xz = xzFile();
        File tar = tarFile();
        if (xz.exists()) { freed += xz.length(); xz.delete(); }
        if (tar.exists()) { freed += tar.length(); tar.delete(); }
        return freed;
    }

    private String sha256(File f) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (InputStream in = new FileInputStream(f)) {
            byte[] b = new byte[65536]; int n;
            while ((n = in.read(b)) > 0) md.update(b, 0, n);
        }
        byte[] d = md.digest();
        StringBuilder sb = new StringBuilder();
        for (byte x : d) sb.append(String.format("%02x", x & 0xff));
        return sb.toString();
    }

    private void releaseAssets() throws Exception {
        List<String> scripts = new ArrayList<>();
        scripts.add("deploy.sh");
        scripts.add("start-docker.sh");
        scripts.add("start-linux.sh");
        scripts.add("stop-linux.sh");
        scripts.add("linux-supervise.sh");
        scripts.add("ssh-passwd.sh");
        scripts.add("98-linux-services.sh");
        scripts.add("99-wifi-adb.sh");
        scripts.add("systemctl-compat.sh");
        scripts.add("install-runc-wrapper.sh");
        scripts.add("daemon.json");
        File tmpDir = new File(getFilesDir(), "scripts");
        tmpDir.mkdirs();
        for (String name : scripts) {
            copyAsset("scripts/" + name, new File(tmpDir, name));
        }
        execSilent("mkdir -p " + SCRIPTS);
        execSilent("cp -f " + tmpDir.getAbsolutePath() + "/* " + SCRIPTS + "/");
        execSilent("chmod 755 " + SCRIPTS + "/*.sh");
    }

    private void copyAsset(String assetPath, File out) throws Exception {
        InputStream in = getAssets().open(assetPath);
        OutputStream os = new FileOutputStream(out);
        byte[] buf = new byte[32768];
        int n;
        while ((n = in.read(buf)) > 0) os.write(buf, 0, n);
        os.close();
        in.close();
    }

    private String suOut(String cmd) {
        try {
            Process p = Runtime.getRuntime().exec(new String[]{"su", "-c", cmd});
            BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()));
            StringBuilder sb = new StringBuilder();
            String line;
            while ((line = r.readLine()) != null) sb.append(line).append("\n");
            p.waitFor();
            return sb.toString();
        } catch (Exception e) {
            return "";
        }
    }

    private void execSilent(String cmd) {
        try { Runtime.getRuntime().exec(new String[]{"su", "-c", cmd}).waitFor(); }
        catch (Exception ignored) {}
    }

    private void appendLog(String s) {
        logBuilder.append(s).append("\n");
        tvLog.setText(logBuilder.toString());
        // 日志追加后自动滚到底部，始终显示最新内容
        logScroll.post(() -> logScroll.fullScroll(View.FOCUS_DOWN));
    }
}
