using System;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using System.Threading;
using System.Diagnostics;
using System.Linq;
using System.Windows.Automation;

namespace ClockDesk {
partial class Desk {
    static void CheckOk(bool condition,string title){
        if(!condition)throw new Exception(title);
        Console.WriteLine("PASS "+title);
    }
    void DrawTest(string name){
        ReadLabel(new DateTime(2025,6,18,13,12,20));
        Ui.Measure(new Size(1096,716));Ui.Arrange(new Rect(0,0,1096,716));Ui.UpdateLayout();
        var bmp=new RenderTargetBitmap(1096,716,96,96,PixelFormats.Pbgra32);bmp.Render(Ui);
        var png=new PngBitmapEncoder();png.Frames.Add(BitmapFrame.Create(bmp));
        using(var f=File.Create(Path.Combine(root,name+".png")))png.Save(f);
    }
    void ClickCheck(Button button){
        if(!button.IsEnabled || button.Visibility!=Visibility.Visible)throw new Exception("unavailable button "+button.Name);
        button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
    }
    void PumpTest(Func<bool> done){
        var frame=new DispatcherFrame();
        var t=new DispatcherTimer{Interval=TimeSpan.FromMilliseconds(50)};
        var timer=Stopwatch.StartNew();
        t.Tick+=delegate{if(done() || timer.Elapsed.TotalSeconds>14)frame.Continue=false;};
        t.Start();Dispatcher.PushFrame(frame);t.Stop();
        if(!done())throw new Exception("window test timeout");
    }
    void WindowCheck(){
        // Render the documentation with fictional data. Never read real attendance records.
        var demo=new Settings(root){Running=true};
        var slots=demo.Plans.Select(p=>new SlotStatus{Id=p.Id,Name=p.Name,Time=p.Time}).ToList();
        slots[0].Show("已打卡",1,"本地已确认").Stamp="08:58:12";
        slots[1].Show("已打卡",1,"本地已确认").Stamp="12:01:35";
        slots[2].Show("待打卡",4,"尚未到打卡时间");
        slots[3].Show("待打卡",4,"尚未到打卡时间");
        ShowSnapshot(new Snapshot{Config=demo,Now=new DateTime(2025,6,18,13,12,20),Slots=slots,
            Ding=true,TaskText="4 项已启用",TaskDetail="模拟数据",TaskTone=1});
        DrawTest("overview");
        var probe=Btn("Test");
        var close=TestPart<Button>("TestClose");
        var retry=TestPart<Button>("TestRetry");
        var summary=TestPart<TextBlock>("TestHeadline");
        CheckOk(probe.Visibility==Visibility.Visible && AutomationProperties.GetName(probe)=="测试","overview entry");
        Navigate(1);CheckOk(probe.Visibility==Visibility.Collapsed,"history hidden");
        Navigate(2);CheckOk(probe.Visibility==Visibility.Collapsed,"settings hidden");
        busy=true;Navigate(0);busy=false;
        CheckOk(probe.Visibility==Visibility.Visible,"back on overview");
        var originalCfg=File.ReadAllText(s.FileName);
        var initial=File.ReadAllText(Path.Combine(root,"state.json"));
        var file=Environment.GetEnvironmentVariable("ClockClickFile");
        foreach(string mode in new[]{"route","covered","wifiout","cancel","min"}){
            File.WriteAllText(file,"");
            Environment.SetEnvironmentVariable("ClockTestMode",mode);
            ClickCheck(testOverlay.Visibility==Visibility.Collapsed?probe:retry);
            CheckOk(!probe.IsEnabled && busy && testOverlay.Visibility==Visibility.Visible && close.IsEnabled,"modal "+mode);
            if(mode=="cancel"){
                PumpTest(()=>currentStep==2||!busy);
                DrawTest("process");
                ClickCheck(close);
            }
            PumpTest(()=>!busy);
            Console.WriteLine(summary.Text);
            CheckOk(TestPart<Panel>("TestStages").Children.Count==6 && close.Content.ToString()=="关闭" && retry.IsEnabled,"result controls "+mode);
            DrawTest("result-"+mode);
            string result=mode=="cancel"?"已取消":mode=="wifiout"?"提示":mode=="covered"?"中止":"通过";
            CheckOk(summary.Text.Contains(result),"result "+mode);
            var found=File.ReadAllLines(file);
            CheckOk(mode=="route"?found.SequenceEqual(new[]{"70,269","300,369","300,269"}):found.Length==0,"only allowed navigation "+mode);
            if(mode=="cancel")ClickCheck(close);
        }
        ClickCheck(close);
        CheckOk(probe.IsEnabled && testOverlay.Visibility==Visibility.Collapsed && ((Panel)Btn("Refresh").Parent).IsEnabled,"close, re-enable");
        CheckOk(initial==File.ReadAllText(Path.Combine(root,"state.json"))&&originalCfg==File.ReadAllText(s.FileName),"no state or configuration changes");
    }
    [STAThread] public static int Main(){
        try{
            var app=new Application{ShutdownMode=ShutdownMode.OnExplicitShutdown};
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(Dispatcher.CurrentDispatcher));
            var path=AppDomain.CurrentDomain.BaseDirectory;
            if(!File.ReadAllText(Path.Combine(path,@"lib\ClockCore.ps1")).StartsWith("# Test double."))throw new Exception("Mock missing");
            Environment.SetEnvironmentVariable("ClockClickFile",Path.Combine(path,"clicks.txt"));
            var w=new Desk(path);
            w.SetInstalled(true);
            w.WindowCheck();
            w.TrayCheck();
            PackageCheck.Run(path);
            SchedulerCheck.Run(path);
            return 0;
        }catch(Exception e){Console.WriteLine(e);return 1;}
    }
}
}
