using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Threading;
using Shape=System.Windows.Shapes.Path;

namespace ClockDesk {
partial class Desk {
    Grid testOverlay;
    readonly string[] stepNames={"查找主窗口","切换到前台","打开考勤面板","截图并识别","Wi-Fi 范围","定位打卡按钮"};
    readonly string[] stepState=new string[6];
    readonly Stopwatch elapsed=new Stopwatch();
    readonly DispatcherTimer testTimer=new DispatcherTimer {Interval=TimeSpan.FromSeconds(1)};
    EventWaitHandle cancelTest;
    int currentStep;
    T TestPart<T>(string id) where T:FrameworkElement {return (T)testOverlay.FindName(id);}

    void InstallWindowTest(){
        var group=(StackPanel)Btn("Refresh").Parent;
        var title=new StackPanel{Orientation=Orientation.Horizontal};
        title.Children.Add(new Shape{Stroke=Brushes.White,StrokeThickness=1.6,StrokeLineJoin=PenLineJoin.Round,
            StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,VerticalAlignment=VerticalAlignment.Center,
            Width=17,Height=17,Data=Geometry.Parse("M1,6 V2 Q1,1 2,1 H6 M11,1 H15 Q16,1 16,2 V6 M16,11 V15 Q16,16 15,16 H11 M6,16 H2 Q1,16 1,15 V11 M6.5,5.5 L11.5,8.5 6.5,11.5Z")});
        var text=Label("测试",13,"White",true);text.Margin=new Thickness(8,0,0,0);title.Children.Add(text);
        var test=new Button{Name="Test",Content=title,Height=35,Padding=Pad(13,5),Margin=new Thickness(0,0,10,0),
            Background=B(Blue),BorderBrush=B(Blue),ToolTip="唤起钉钉并定位打卡按钮。只点击导航入口，不提交打卡。"};
        AutomationProperties.SetName(test,"测试");
        group.Children.Insert(group.Children.IndexOf(Btn("Refresh")),test);
        Ui.RegisterName(test.Name,test);
        using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream("WindowTest.xaml"))
            testOverlay=(Grid)XamlReader.Load(stream);
        Ui.Children.Add(testOverlay);
        test.Click+=delegate{StartWindowTest();};
        TestPart<Button>("TestRetry").Click+=delegate{StartWindowTest();};
        TestPart<Button>("TestClose").Click+=delegate{StopOrCloseTest();};
        PreviewKeyDown+=(o,e)=>{
            if(e.Key==Key.Escape && testOverlay.Visibility==Visibility.Visible){e.Handled=true;StopOrCloseTest();}
        };
        Closing+=(o,e)=>{if(cancelTest!=null){e.Cancel=true;StopOrCloseTest();}};
        testTimer.Tick+=delegate{UpdateTestTime();};
    }
    void UpdateTestTime(){
        TestPart<TextBlock>("TestTime").Text=elapsed.Elapsed.TotalSeconds.ToString("0.0")+" 秒";
    }
    void SetSummary(string message,int level){
        TestPart<Border>("TestSummary").Background=B(tint[level]);
        var line=TestPart<TextBlock>("TestHeadline");
        line.Text=message;line.Foreground=B(tone[level]);line.ToolTip=message;
    }
    void Step(int index,string state,string detail){
        int level=state=="pass"?1:state=="warn"?2:state=="fail"?3:state=="run"?4:0;
        string badge=state=="skip"?"跳过":new[]{"待测试","通过","提示","失败","测试中"}[level];
        var rows=TestPart<StackPanel>("TestStages").Children;
        var row=new Grid{MinHeight=54};
        foreach(int width in new[]{29,112}) row.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(width)});
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(67)});
        var num=Label((index+1).ToString(),12,tone[level],true);
        num.HorizontalAlignment=HorizontalAlignment.Center;
        Put(row,0,new Border{Width=21,Height=21,Child=num,HorizontalAlignment=HorizontalAlignment.Left,Background=B(tint[level]),CornerRadius=new CornerRadius(11)});
        Put(row,1,Label(stepNames[index],14,Dark,true));
        var info=Label(detail,13,level==3?tone[3]:Hint);
        info.TextWrapping=TextWrapping.Wrap;info.LineHeight=19;info.MaxHeight=57;info.ToolTip=detail;
        Put(row,2,info);
        var marker=Chip(badge,level);marker.HorizontalAlignment=HorizontalAlignment.Right;
        Put(row,3,marker);
        var border=new Border{Child=row,BorderBrush=B("#EAEDF5"),BorderThickness=new Thickness(0,index==0?0:1,0,0)};
        if(rows.Count>index)rows.RemoveAt(index);
        rows.Insert(index,border);
        stepState[index]=state;
        currentStep=index;
    }
    void ProgressLine(string message){
        if(message==null || cancelTest==null || cancelTest.WaitOne(0))return;
        var parts=message.Split(new[]{'|'},4);
        int n;
        if(parts.Length!=4 || parts[0]!="TEST" || !int.TryParse(parts[1],out n) || n<1 || n>stepNames.Length)return;
        Step(n-1,parts[2],parts[3]);
        SetSummary("第 "+n+" / "+stepNames.Length+" 步     "+stepNames[n-1],4);
    }
    void StopOrCloseTest(){
        if(cancelTest!=null){
            cancelTest.Set();
            TestPart<Button>("TestClose").IsEnabled=false;
            SetSummary("正在停止测试…",4);
            return;
        }
        testOverlay.Visibility=Visibility.Collapsed;
        foreach(UIElement child in Ui.Children)if(child!=testOverlay)child.IsEnabled=true;
        Btn("Test").Focus();
        Refresh();
    }
    async void StartWindowTest(){
        if(busy || page!=0 || cancelTest!=null)return;
        busy=true;
        foreach(UIElement child in Ui.Children)if(child!=testOverlay)child.IsEnabled=false;
        testOverlay.Visibility=Visibility.Visible;
        var close=TestPart<Button>("TestClose");
        close.Content="取消测试";close.IsEnabled=true;close.Focus();
        TestPart<Button>("TestRetry").Visibility=Visibility.Collapsed;
        var hint=TestPart<TextBlock>("TestHint");
        hint.Text="钉钉会切到前台。请暂时不要操作键鼠，测试只会点击导航入口。";
        for(int i=0;i<stepNames.Length;i++)Step(i,"pending","—");
        Step(0,"run","正在准备测试…");
        SetSummary("正在检查运行环境…",4);
        elapsed.Restart();UpdateTestTime();testTimer.Start();
        try {
            var id=Guid.NewGuid().ToString("N");
            cancelTest=new EventWaitHandle(false,EventResetMode.ManualReset,@"Local\ClockDeskTest-"+id);
            int code=await Task.Run(()=>RunWindowTest(root,id,cancelTest,line=>Dispatcher.Invoke(()=>ProgressLine(line))));
            if(cancelTest.WaitOne(0)){
                if(stepState[currentStep]=="run")Step(currentStep,"skip","已取消");
                SetSummary("测试已取消，未提交打卡",0);
            }else if(stepState.Contains("fail")){
                int failed=Array.IndexOf(stepState,"fail");
                SetSummary("测试中止，停在第 "+(failed+1)+" 步「"+stepNames[failed]+"」",3);
            }else if(code!=0 || !stepState.All(s=>s=="pass" || s=="warn" || s=="skip")){
                throw new Exception("测试未返回完整结果，请检查本机测试脚本");
            }else if(stepState.Contains("warn")){
                SetSummary("测试结束，有 "+stepState.Count(s=>s=="warn")+" 项提示需要核对",2);
            }else SetSummary("测试通过，已定位按钮并在点击前停止",1);
        }catch(Exception ex){
            Step(currentStep,"fail",ex.GetBaseException().Message);
            SetSummary("测试未完成，请查看上方原因",3);
        }finally{
            if(cancelTest!=null)cancelTest.Dispose();
            cancelTest=null;
            testTimer.Stop();elapsed.Stop();UpdateTestTime();
            hint.Text="本次测试没有点击打卡按钮，也没有修改排班或打卡记录。";
            for(int i=0;i<stepNames.Length;i++)if(stepState[i]=="pending")Step(i,"skip","未执行");
            close.Content="关闭";close.IsEnabled=true;
            TestPart<Button>("TestRetry").Visibility=Visibility.Visible;
            busy=false;close.Focus();
        }
    }

    // The manual test never launches the scheduled worker or passes slot arguments.
    internal static int RunWindowTest(string path,string id,EventWaitHandle stop,Action<string> progress){
        var file=Path.Combine(path,"Test-ClockWindow.ps1");
        if(!File.Exists(file))throw new FileNotFoundException("缺少本机窗口测试脚本 Test-ClockWindow.ps1");
        var cfg=new Settings(path);
        var now=DateTime.Now;
        if(cfg.Running && !cfg.Dry && !cfg.Rest(now) && cfg.Plans.Any(p=>
            new[]{p.Trigger,p.Retry}.Any(t=>t>=now.TimeOfDay.TotalSeconds && t-now.TimeOfDay.TotalSeconds<=120)))
            throw new InvalidOperationException("两分钟内有定时任务，请等任务结束后再测试");
        var info=new ProcessStartInfo{
            FileName=Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe"),
            Arguments="-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \""+file+"\" -RunId "+id,
            WorkingDirectory=path,CreateNoWindow=true,UseShellExecute=false,WindowStyle=ProcessWindowStyle.Hidden,
            RedirectStandardOutput=true,RedirectStandardError=true,StandardOutputEncoding=Encoding.UTF8
        };
        using(var process=new Process{StartInfo=info}){
            if(stop.WaitOne(0))return 1;
            process.Start();
            var error=process.StandardError.ReadToEndAsync();
            var line=process.StandardOutput.ReadLineAsync();
            var clock=Stopwatch.StartNew();
            var stopping=new Stopwatch();
            bool timeout=false;
            while(true){
                bool done=process.WaitForExit(100);
                while(line!=null && (line.IsCompleted || (done && line.Wait(700)))){
                    if(line.Result==null){line=null;break;}
                    progress(line.Result);
                    line=process.StandardOutput.ReadLineAsync();
                }
                if(done)break;
                if(clock.Elapsed.TotalSeconds>=100 && !stop.WaitOne(0)){timeout=true;stop.Set();}
                if(stop.WaitOne(0) && !stopping.IsRunning)stopping.Start();
                if(stopping.Elapsed.TotalSeconds>=8){
                    try{process.Kill();}catch(InvalidOperationException){}
                    if(!process.WaitForExit(3000))throw new TimeoutException("测试进程未能退出，请检查系统状态");
                    break;
                }
            }
            if(timeout)throw new TimeoutException("测试已超时，请检查钉钉是否正常响应");
            if(process.ExitCode!=0 && !stop.WaitOne(0) && error.IsCompleted && !string.IsNullOrWhiteSpace(error.Result))
                throw new Exception("无法运行窗口测试，请检查本机 PowerShell 及测试脚本");
            return process.ExitCode;
        }
    }
}
}
