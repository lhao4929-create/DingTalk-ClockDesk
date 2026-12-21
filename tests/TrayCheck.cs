using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Runtime.InteropServices;

namespace ClockDesk {
partial class Desk {
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    sealed class TestTray:ITray {
        public bool Disposed;
        public int Hidden;
        public void Update(Settings config){}
        public void NotifyHidden(){Hidden++;}
        public void Dispose(){Disposed=true;}
    }
    void TrayCheck() {
        var adapter=new TestTray();
        AttachTray(adapter);
        var config=File.ReadAllText(s.FileName);
        var state=File.ReadAllText(Path.Combine(root,"state.json"));
        ShowInTaskbar=false;
        ShowActivated=false;
        Opacity=0;
        Show();
        PumpTest(()=>IsLoaded);
        var hwnd=new WindowInteropHelper(this).Handle;
        ClickCheck(Btn("HideToTray"));
        CheckOk(!IsVisible && !timer.IsEnabled && adapter.Hidden==1,"tray button hides window and stops refresh");
        RestoreDesk();
        CheckOk(IsVisible && timer.IsEnabled,"tray restores window and refresh timer");
        WindowState=WindowState.Minimized;
        PumpTest(()=>!IsVisible);
        CheckOk(!stopped && adapter.Hidden==2,"minimize to tray");
        RestoreDesk();
        CheckOk(IsVisible && WindowState==WindowState.Normal && !IsIconic(hwnd) && IsWindowVisible(hwnd),"restore normal window including native state");
        SystemCommands.MinimizeWindow(this);
        PumpTest(()=>!IsVisible);
        CheckOk(!IsWindowVisible(hwnd),"title bar minimize hides native window");
        RestoreDesk();
        CheckOk(IsVisible && !IsIconic(hwnd) && IsWindowVisible(hwnd),"native title bar restore");
        WindowState=WindowState.Maximized;
        SystemCommands.MinimizeWindow(this);
        PumpTest(()=>!IsVisible);
        RestoreDesk();
        CheckOk(IsVisible && WindowState==WindowState.Maximized && !IsIconic(hwnd) && IsWindowVisible(hwnd),"restore previously maximized window");
        WindowState=WindowState.Normal;
        Navigate(2);
        times[0].Text="08:45";
        Close();
        PumpTest(()=>!IsVisible);
        CheckOk(dirty && !adapter.Disposed && !stopped,"close keeps unsaved edits resident");
        var key=DesktopHost.Key(root,false);
        using(var primary=new InstanceGate(key)){
            primary.Listen(()=>Post(RestoreDesk));
            var second=Task.Run(()=>{using(var gate=new InstanceGate(key))return gate.IsOwner;});
            PumpTest(()=>second.IsCompleted && IsVisible);
            CheckOk(primary.IsOwner && !second.Result && page==2 && times[0].Text=="08:45","second launch restores same editor");
        }
        LoadSettings();
        Navigate(0);
        ToTray();
        Environment.SetEnvironmentVariable("ClockTestMode","cancel");
        TestFromTray();
        PumpTest(()=>currentStep==2 || !busy);
        CheckOk(IsVisible && busy,"tray can launch navigation test");
        Close();
        PumpTest(()=>!busy && !IsVisible);
        CheckOk(TestPart<TextBlock>("TestHeadline").Text.Contains("取消"),"closing cancels test before hiding");
        RestoreDesk();
        StopOrCloseTest();
        ToTray();
        ExitDesk();
        CheckOk(stopped && adapter.Disposed && !timer.IsEnabled,"explicit exit releases tray");
        CheckOk(config==File.ReadAllText(s.FileName)&&state==File.ReadAllText(Path.Combine(root,"state.json")),"tray leaves configuration and records intact");
    }
}
}
