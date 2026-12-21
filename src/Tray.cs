using System;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Input;
using System.Windows.Threading;
using Forms=System.Windows.Forms;

[assembly: AssemblyTitle(ClockDesk.Product.Title)]
[assembly: AssemblyProduct(ClockDesk.Product.Title)]
[assembly: AssemblyDescription("本地排班、钉钉窗口识别测试与任务栏托盘")]
[assembly: AssemblyVersion("2.1.0.0")]
[assembly: AssemblyFileVersion("2.1.0.0")]

namespace ClockDesk {
internal static class Product {
    internal const string Title="钉钉自动化打卡程序win版本";
    internal const string Version="2.1.0";
}

// Reopening the shortcut signals the resident window, including while it is hidden.
internal sealed class InstanceGate:IDisposable {
    readonly Mutex mutex;
    readonly EventWaitHandle restore;
    readonly bool owner;
    RegisteredWaitHandle registration;
    internal bool IsOwner {get{return owner;}}
    internal InstanceGate(string key) {
        restore=new EventWaitHandle(false,EventResetMode.AutoReset,key+".Restore");
        mutex=new Mutex(false,key);
        try{owner=mutex.WaitOne(0);}catch(AbandonedMutexException){owner=true;}
        if(!owner)restore.Set();
    }
    internal void Listen(Action callback) {
        if(!owner)throw new InvalidOperationException();
        registration=ThreadPool.RegisterWaitForSingleObject(restore,(state,timedOut)=>callback(),null,Timeout.Infinite,false);
    }
    public void Dispose() {
        if(registration!=null)registration.Unregister(null);
        if(owner)mutex.ReleaseMutex();
        mutex.Dispose();
        restore.Dispose();
    }
}

internal static class DesktopHost {
    internal static string Key(string root,bool installed){
        if(installed)return @"Local\ClockDeskV2Main";
        var folder=Path.GetFullPath(root).TrimEnd('\\').ToUpperInvariant();
        using(var hash=System.Security.Cryptography.SHA256.Create())
            return @"Local\ClockDesk."+BitConverter.ToString(hash.ComputeHash(Encoding.UTF8.GetBytes(folder)),0,12);
    }
    internal static void Run(string root,bool installed) {
        using(var gate=new InstanceGate(Key(root,installed))){
            if(!gate.IsOwner)return;
            var app=new Application{ShutdownMode=ShutdownMode.OnMainWindowClose};
            var desk=new Desk(root);
            app.MainWindow=desk;
            desk.SetInstalled(installed);
            app.SessionEnding+=delegate{desk.EndSession();};
            gate.Listen(()=>desk.Post(desk.RestoreDesk));
            try {
                try{desk.AttachTray(new SystemTray(desk));}
                catch(Exception){desk.DisableTray();}
                app.Run(desk);
            }finally{desk.ReleaseTray();}
        }
    }
}

internal interface ITray:IDisposable {
    void Update(Settings config);
    void NotifyHidden();
}

internal sealed class SystemTray:ITray {
    readonly Forms.NotifyIcon icon=new Forms.NotifyIcon();
    readonly Forms.ContextMenuStrip menu=new Forms.ContextMenuStrip();
    readonly Icon image;
    bool notified;
    internal SystemTray(Desk desk) {
        try {
            image=Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location) ??
                (Icon)SystemIcons.Application.Clone();
            icon.Icon=image;
            icon.Text=Product.Title;
            menu.ShowImageMargin=false;
            menu.Items.Add("打开主界面",null,delegate{desk.Post(desk.RestoreDesk);});
            menu.Items.Add("窗口识别测试（不打卡）",null,delegate{desk.Post(desk.TestFromTray);});
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add("退出界面（保留计划任务）",null,delegate{desk.Post(desk.ExitDesk);});
            icon.ContextMenuStrip=menu;
            icon.MouseClick+=(sender,e)=>{if(e.Button==Forms.MouseButtons.Left)desk.Post(desk.RestoreDesk);};
            icon.BalloonTipClicked+=delegate{desk.Post(desk.RestoreDesk);};
            icon.Visible=true;
        }catch{Dispose();throw;}
    }
    public void Update(Settings config){
        string status=!config.Running?"已暂停":config.Dry?"试运行":"已开启";
        var value=Product.Title+"\n自动打卡"+status+" · 单击打开，右键更多";
        if(icon.Text!=value)icon.Text=value;
    }
    public void NotifyHidden(){
        if(notified)return;
        notified=true;
        try{icon.ShowBalloonTip(2500,"已收至系统托盘","单击图标恢复，右键可测试或退出。定时任务保持原设置。",Forms.ToolTipIcon.Info);}
        catch(InvalidOperationException){}
    }
    public void Dispose(){
        icon.Visible=false;
        icon.Dispose();
        menu.Dispose();
        if(image!=null)image.Dispose();
    }
}

partial class Desk {
    ITray tray;
    bool installed,exitRequested,ending,exitWhenReady,restoring;
    WindowState priorState=WindowState.Normal;

    internal void SetInstalled(bool value){
        if(installed==value)return;
        installed=value;
        Menu();
    }
    internal void Post(Action action){
        if(Dispatcher.HasShutdownStarted)return;
        Dispatcher.BeginInvoke(DispatcherPriority.Normal,new Action(()=>{if(!stopped&&!ending)action();}));
    }
    internal void AttachTray(ITray adapter){
        tray=adapter;
        tray.Update(s);
    }
    internal void ReleaseTray(){
        if(tray!=null){tray.Dispose();tray=null;}
    }
    internal void DisableTray(){
        ReleaseTray();
        Btn("HideToTray").Visibility=Visibility.Collapsed;
    }
    void InitializeWindowLifetime(){
        Txt("VersionLabel").Text="Windows   v"+Product.Version;
        Btn("HideToTray").Click+=delegate{ToTray();};
        PreviewKeyDown+=(sender,e)=>{
            if(e.Key==Key.Q && Keyboard.Modifiers==ModifierKeys.Control && !e.IsRepeat){
                e.Handled=true;
                ExitDesk();
            }
        };
        StateChanged+=delegate{
            if(restoring)return;
            if(WindowState!=WindowState.Minimized)priorState=WindowState;
            else if(tray!=null)ToTray();
        };
        Closing+=(sender,e)=>{
            if(ending)return;
            if(!exitRequested && tray!=null){
                e.Cancel=true;
                if(cancelTest!=null)StopOrCloseTest();
                Post(ToTray);
                return;
            }
            if(busy){
                e.Cancel=true;
                if(cancelTest!=null){exitWhenReady=true;StopOrCloseTest();}
                return;
            }
            if(!Discard()){exitRequested=false;e.Cancel=true;}
        };
        Closed+=delegate{ReleaseTray();};
    }
    internal void ToTray(){
        if(tray==null || ending || stopped || !IsVisible)return;
        if(cancelTest!=null)StopOrCloseTest();
        timer.Stop();
        Hide();
        tray.NotifyHidden();
    }
    internal void RestoreDesk(){
        if(stopped || ending || restoring)return;
        restoring=true;
        try {
            // WPF can change WindowState while hidden without restoring the native window.
            bool minimized=WindowState==WindowState.Minimized;
            if(!IsVisible)Show();
            if(minimized || WindowState==WindowState.Minimized)WindowState=priorState;
        } finally {restoring=false;}
        if(ShowActivated)Activate();
        timer.Start();
        if(busy || testOverlay.Visibility==Visibility.Visible)return;
        if(page==0)Refresh();else if(page==1)History();
    }
    internal void TestFromTray(){
        RestoreDesk();
        if(stopped || busy || ending || testOverlay.Visibility==Visibility.Visible)return;
        if(page!=0)Navigate(0);
        if(page==0)StartWindowTest();
    }
    internal void ExitDesk(){
        if(ending || stopped)return;
        if(cancelTest!=null){exitWhenReady=true;StopOrCloseTest();return;}
        if(busy){RestoreDesk();return;}
        if(dirty)RestoreDesk();
        exitRequested=true;
        Close();
    }
    void FinishDeferredExit(){
        if(!exitWhenReady)return;
        exitWhenReady=false;
        Post(ExitDesk);
    }
    internal void EndSession(){
        ending=true;
        if(cancelTest!=null)cancelTest.Set();
        ReleaseTray();
    }
}
}
