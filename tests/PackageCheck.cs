using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace ClockDesk {
static class PackageCheck {
    static void Ensure(bool ok,string description){
        if(!ok)throw new Exception(description);
        Console.WriteLine("PASS "+description);
    }
    static void RenderInstaller(string path){
        var setup=new Installer();
        var ui=(Grid)((Viewbox)setup.Content).Child;
        var go=(Button)ui.FindName("Go");
        setup.Display(new ProbeResult{ok=false,lines=new[]{"[异常] 模拟缺少组件"}});
        Ensure(!go.IsEnabled,"failed environment check blocks installation");
        setup.Display(new ProbeResult{ok=true,dingPath=@"C:\Program Files\DingTalk\DingTalk.exe",lines=new[]{
            "[通过] Windows 11   ·   Windows PowerShell 5.1",
            "[通过] 打卡、窗口识别测试与通知脚本完整",
            "[通过] .NET Framework、桌面识别和系统托盘组件可用",
            "[通过] 主屏 1920 × 1080   ·   缩放 100%",
            "[通过] 简体中文文字识别引擎可用",
            "[通过] 已找到钉钉客户端",
            "[提示] 检测到钉钉进程，请自行确认登录状态。",
            "[通过] Windows 计划任务服务可连接，安装时将核对写入权限。",
            "[通过] 当前账户可使用桌面快捷方式组件"
        }});
        Ensure(go.IsEnabled,"valid environment enables installation");
        ui.Measure(new Size(658,614));ui.Arrange(new Rect(0,0,658,614));ui.UpdateLayout();
        var bmp=new RenderTargetBitmap(658,614,96,96,PixelFormats.Pbgra32);bmp.Render(ui);
        var png=new PngBitmapEncoder();png.Frames.Add(BitmapFrame.Create(bmp));
        using(var f=File.Create(Path.Combine(path,"installer.png")))png.Save(f);
    }
    internal static void Run(string path) {
        Package.Root=Path.Combine(path,"模拟用户 安装");
        var temp=Path.Combine(path,"unpack");
        Package.Extract(temp);
        RenderInstaller(path);
        var jobs=new IsolatedScheduler{Denied="DingTalkAutoClock_pm-in"};
        bool linked=false;
        Action<bool> link=remove=>linked=!remove;
        string client=@"X:\测试\DingTalk.exe";
        try {Package.Install(client,jobs.Install,link);throw new Exception("installation not blocked");}
        catch(Exception e){if(!e.Message.Contains("denied"))throw;}
        Ensure(!linked && !Package.Installed && !File.Exists(Package.Binary) && jobs.Tasks.Count==0,"failed installation rolls back");
        jobs.Denied=null;
        Package.Install(client,jobs.Install,link);
        var cfg=new Settings(Package.Root);
        var state=Path.Combine(Package.Root,"state.json");
        Ensure(Package.Installed && linked && !cfg.Running && cfg.Quiet && jobs.Tasks.Count==5 && Package.ReadDing()==client &&
            File.ReadAllText(state)=="{}","fresh install is paused with five tasks and empty history");
        foreach(var file in Package.Items) {
            var installed=Path.Combine(Package.Root,file);
            if(!File.ReadAllBytes(installed).SequenceEqual(File.ReadAllBytes(Path.Combine(temp,file))))
                throw new Exception("resource mismatch "+file);
        }
        Ensure(Package.Items.Contains("Test-ClockWindow.ps1"),"test script included and payload byte-checked");
        cfg.Running=true;
        cfg.Plans[0].Time="08:30";
        Store.Save(cfg,(r,plans)=>plans.Select(p=>(IUpdate)new TaskEdit(jobs,r,p)).ToList());
        File.WriteAllText(state,"{\"2025-06-18\":{}}");
        File.Delete(Path.Combine(Package.Root,"Test-ClockWindow.ps1"));
        Package.Install(client,jobs.Install,link);
        cfg=new Settings(Package.Root);
        Ensure(cfg.Running && cfg.Plans[0].Time=="08:30" && File.ReadAllText(state).Contains("2025-06-18") &&
            File.Exists(Path.Combine(Package.Root,"Test-ClockWindow.ps1")),"update preserves schedule and records and restores missing files");
        jobs.Denied="DingTalkAutoClock_pm-in";
        try{Package.Remove(jobs.Remove,link);throw new Exception("uninstall not blocked");}
        catch(Exception e){if(!e.Message.Contains("denied"))throw;}
        Ensure(linked && Package.Installed && jobs.Tasks.Count==5,"failed task removal rolls back");
        jobs.Denied=null;
        Package.Remove(jobs.Remove,link);
        Ensure(!linked && !Package.Installed && jobs.Tasks.Count==0 && File.Exists(state) && File.Exists(Package.Config) &&
            !Package.Items.Any(file=>File.Exists(Path.Combine(Package.Root,file))),"removal retains only local data");
        Package.Install(client,jobs.Install,link);
        Ensure(!new Settings(Package.Root).Running && new Settings(Package.Root).Plans[0].Time=="08:30","reinstall preserves schedule and starts paused");
        Package.Remove(jobs.Remove,link);
    }
}
}
