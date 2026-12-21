using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Markup;
using Microsoft.Win32;
using Map=System.Collections.Generic.Dictionary<string,object>;

namespace ClockDesk {
class ProbeResult {
    public bool ok{get;set;}
    public string dingPath{get;set;}
    public string[] lines{get;set;}
}
static class Package {
    internal static string Root=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"ClockDeskPortable");
    internal static string Binary{get{return Path.Combine(Root,"ClockDesk.exe");}}
    internal static string Config{get{return Path.Combine(Root,@"config\settings.json");}}
    internal static string Marker{get{return Path.Combine(Root,"ClockDesk.install");}}
    internal static string Shortcut{get{return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),Product.Title+".lnk");}}
    internal static readonly string Self=Assembly.GetExecutingAssembly().Location;
    internal static bool Installed{get{return File.Exists(Marker)&&File.ReadAllText(Marker)=="ClockDesk-v2";}}
    internal static bool Local{get{return string.Equals(Self,Binary,StringComparison.OrdinalIgnoreCase);}}
    internal static readonly string[] Items={"Start-AutoClock.ps1","Test-ClockWindow.ps1",@"lib\ClockCore.ps1",@"lib\Notify.ps1",@"lib\Client.ps1","Probe.ps1"};
    static byte[] Resource(string id){
        using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream(id))
        using(var buffer=new MemoryStream()){
            if(stream==null)throw new IOException("安装文件不完整，缺少 "+id);
            stream.CopyTo(buffer);return buffer.ToArray();
        }
    }
    internal static void Extract(string folder){
        Directory.CreateDirectory(Path.Combine(folder,"lib"));
        foreach(var f in Items)File.WriteAllBytes(Path.Combine(folder,f),Resource(Path.GetFileName(f)));
        File.WriteAllBytes(Path.Combine(folder,"defaults.json"),Resource("defaults.json"));
    }
    internal static string ReadDing(){
        try{var map=new JavaScriptSerializer().Deserialize<Map>(File.ReadAllText(Config));return (string)map["dingPath"]??"";}catch{return "";}
    }
    internal static ProbeResult Probe(string folder,string ding){
        var result=Path.Combine(folder,Guid.NewGuid().ToString("N")+".json");
        var exe=Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe");
        if(!File.Exists(exe))throw new Exception("未找到 Windows PowerShell 5.1。");
        string args="-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \""+Path.Combine(folder,"Probe.ps1")+"\" -ResultPath \""+result+"\"";
        if(!string.IsNullOrWhiteSpace(ding) && File.Exists(ding)&&ding.IndexOf('"')<0)args+=" -DingPath \""+ding+"\"";
        using(var proc=Process.Start(new ProcessStartInfo(exe,args){CreateNoWindow=true,UseShellExecute=false,WorkingDirectory=folder})){
            if(!proc.WaitForExit(45000)){try{proc.Kill();}catch{}throw new Exception("自检超时，请检查 Windows 任务计划服务。");}
        }
        if(!File.Exists(result))throw new Exception("没有收到自检结果，请检查 PowerShell 是否被系统限制。");
        try{
            var r=new JavaScriptSerializer().Deserialize<ProbeResult>(File.ReadAllText(result));
            if(r==null||r.lines==null)throw new Exception("自检结果不完整。");
            if(!File.Exists(r.dingPath)||!string.Equals(Path.GetFileName(r.dingPath),"DingTalk.exe",StringComparison.OrdinalIgnoreCase))r.ok=false;
            return r;
        }finally{File.Delete(result);}
    }
    internal static byte[] SettingsBytes(string path,bool existing){
        var js=new JavaScriptSerializer();
        var map=js.Deserialize<Map>(existing?File.ReadAllText(Config):Encoding.UTF8.GetString(Resource("defaults.json")).TrimStart('\uFEFF'));
        map["dingPath"]=path;
        if(!Installed)map["enabled"]=false;
        return new UTF8Encoding(false).GetBytes(js.Serialize(map));
    }
    static void Link(bool remove){
        dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        dynamic link=shell.CreateShortcut(Shortcut);
        if(File.Exists(Shortcut)&&!string.Equals((string)link.TargetPath,Binary,StringComparison.OrdinalIgnoreCase)){
            if(remove)return;
            throw new Exception("桌面上已有其他程序的同名快捷方式。");
        }
        if(remove){if(File.Exists(Shortcut))File.Delete(Shortcut);return;}
        link.TargetPath=Binary;link.WorkingDirectory=Root;link.IconLocation=Binary+",0";link.Save();
    }
    internal static void Install(string path,Action<Settings> register,Action<bool> shortcut){
        bool existing=Installed;
        string flag=Path.Combine(Root,"ClockDesk.data");
        if(!existing&&Directory.Exists(Root)&&Directory.EnumerateFileSystemEntries(Root).Any()&&
           (!File.Exists(flag)||File.ReadAllText(flag)!="ClockDesk-v2"))
            throw new Exception("安装目录已有其他文件，未覆盖。\n"+Root);
        var prior=new Dictionary<string,byte[]>();
        bool linked=false,hadLink=File.Exists(Shortcut);
        Action<string,byte[]> put=(file,bytes)=>{
            if(File.Exists(file)&&File.ReadAllBytes(file).SequenceEqual(bytes))return;
            var old=File.Exists(file)?File.ReadAllBytes(file):null;
            string tmp=file+"."+Guid.NewGuid().ToString("N")+".tmp";
            try{
                File.WriteAllBytes(tmp,bytes);
                if(old==null)File.Move(tmp,file);else File.Replace(tmp,file,null);
                prior[file]=old;
            }finally{if(File.Exists(tmp))File.Delete(tmp);}
        };
        Directory.CreateDirectory(Root);
        try{
            put(Path.Combine(Root,"ClockDesk.data"),Encoding.UTF8.GetBytes("ClockDesk-v2"));
            foreach(string d in new[]{"config","lib","logs","evidence"})Directory.CreateDirectory(Path.Combine(Root,d));
            foreach(string rel in Items)put(Path.Combine(Root,rel),Resource(Path.GetFileName(rel)));
            if(!Local)put(Binary,File.ReadAllBytes(Self));
            put(Config,SettingsBytes(path,File.Exists(Config)));
            if(!File.Exists(Path.Combine(Root,"state.json")))put(Path.Combine(Root,"state.json"),Encoding.UTF8.GetBytes("{}"));
            put(Marker,Encoding.UTF8.GetBytes("ClockDesk-v2"));
            var cfg=new Settings(Root);
            shortcut(false);linked=true;
            register(cfg);
        }catch{
            if(linked&&!hadLink)try{shortcut(true);}catch{}
            foreach(var pair in prior.Reverse()){
                if(pair.Value==null)File.Delete(pair.Key);else File.WriteAllBytes(pair.Key,pair.Value);
            }
            foreach(var rel in new[]{"logs","evidence","lib","config",""}){
                var dir=Path.Combine(Root,rel);
                if(!existing&&Directory.Exists(dir)&&!Directory.EnumerateFileSystemEntries(dir).Any())Directory.Delete(dir);
            }
            throw;
        }
    }
    static void RetireOldLink(){
        // Only retire an earlier shortcut that points to this exact installation.
        try{
            var old=Path.Combine(Path.GetDirectoryName(Shortcut),"打卡助手（便携版）.lnk");
            if(!File.Exists(old))return;
            dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
            dynamic link=shell.CreateShortcut(old);
            if(string.Equals((string)link.TargetPath,Binary,StringComparison.OrdinalIgnoreCase) &&
                string.IsNullOrEmpty((string)link.Arguments))File.Delete(old);
        }catch{}
    }
    internal static void Deploy(string path){
        Install(path,TaskRegistration.Install,Link);
        RetireOldLink();
    }
    internal static void Remove(){Remove(TaskRegistration.Uninstall,Link);RetireOldLink();}
    internal static void Remove(Action<string> unregister,Action<bool> shortcut){
        if(!Installed||Local)throw new Exception("请退出助手并使用原安装包卸载。");
        if(InUse())throw new Exception("请右键单击右下角托盘图标，选择「退出界面」，然后再卸载。");
        unregister(Root);
        shortcut(true);
        foreach(string f in Items)File.Delete(Path.Combine(Root,f));
        File.Delete(Binary);File.Delete(Marker);
    }
    internal static bool InUse(){
        if(!File.Exists(Binary))return false;
        try{using(var f=File.Open(Binary,FileMode.Open,FileAccess.ReadWrite,FileShare.None)){}return false;}catch{return true;}
    }
}
class Installer:Window {
    Grid ui;
    string folder,selected;
    bool busy;
    ProbeResult result;
    T El<T>(string name)where T:FrameworkElement{return (T)ui.FindName(name);}
    TextBlock Txt(string name){return El<TextBlock>(name);}
    Button Btn(string name){return El<Button>(name);}
    void Busy(bool value){
        busy=value;
        foreach(var id in new[]{"Go","Browse","Again","Remove"})Btn(id).IsEnabled=!value;
        Btn("Go").IsEnabled=!value&&(Package.Local || (result!=null&&result.ok));
    }
    internal Installer(){
        Title=Product.Title+"  ·  安装与自检";WindowStartupLocation=WindowStartupLocation.CenterScreen;
        using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream("Installer.xaml"))ui=(Grid)XamlReader.Load(stream);
        Content=new Viewbox{Child=ui}; Background=ui.Background;
        double scale=Math.Min(1,Math.Min((SystemParameters.WorkArea.Height-48)/614,(SystemParameters.WorkArea.Width-20)/658));
        Width=658*scale+16;Height=614*scale+39;
        folder=Path.Combine(Path.GetTempPath(),"ClockDesk-"+Guid.NewGuid().ToString("N"));
        selected=Package.ReadDing();
        Txt("Title").Text=Product.Title+"   v"+Product.Version;
        if(Package.Installed){
            Txt("Subtitle").Text="环境自检只读取运行条件，不提交打卡。";
            Btn("Go").Content=Package.Local?"完成":"更新或修复";
        }
        if(Package.Local)Btn("Browse").Visibility=Visibility.Collapsed;
        Btn("Remove").Visibility=Package.Installed&&!Package.Local?Visibility.Visible:Visibility.Collapsed;
        Txt("Help").Text=Package.Local?"请在今日概览点击「测试」验证实际窗口。更新或卸载请先从托盘退出，\n再运行下载的安装包。":
            Package.Installed?"更新会保留排班、记录和开关状态，并重新注册本版本任务。\n请先在托盘右键选择「退出界面」，再更新或卸载。":
            "安装到当前账户，创建桌面快捷方式和 5 个计划任务。首次安装默认暂停。\n建议先点击首页「测试」，再设置排班并开启自动打卡。";
        Btn("Go").ToolTip=Package.Root;
        Busy(false);
        Btn("Again").Click+=delegate{Check();};
        Btn("Browse").Click+=delegate{
            var dlg=new OpenFileDialog{Filter="钉钉客户端|DingTalk.exe",Title="选择钉钉安装目录内的 DingTalk.exe"};
            if(dlg.ShowDialog()==true){selected=dlg.FileName;Check();}
        };
        Btn("Go").Click+=delegate{if(Package.Local)Close();else Apply(false);};
        Btn("Remove").Click+=delegate{Apply(true);};
        Closing+=(o,e)=>e.Cancel=busy;
        Closed+=delegate{
            try{foreach(var f in Package.Items.Concat(new[]{"defaults.json"}))File.Delete(Path.Combine(folder,f));
            Directory.Delete(Path.Combine(folder,"lib"));Directory.Delete(folder);}catch{}
        };
        Loaded+=delegate{Check();};
    }
    internal void Display(ProbeResult info){
        result=info;
        var details=Txt("Details");
        details.Inlines.Clear();
        foreach(var line in info.lines){
            if(string.IsNullOrWhiteSpace(line))continue;
            if(details.Inlines.Count>0)details.Inlines.Add(new LineBreak());
            var end=line.IndexOf(']');
            string heading=end>0?line.Substring(1,end-1):"提示";
            var brush=heading=="通过"?"#08795A":heading=="提示"?"#965A09":"#B83350";
            details.Inlines.Add(new Run(heading+"    "){Foreground=(Brush)new BrushConverter().ConvertFromString(brush),FontWeight=FontWeights.SemiBold});
            details.Inlines.Add(new Run(line.Substring(end+1).TrimStart()));
        }
        Txt("Hint").Text=result.ok?"自检通过":"自检未通过，请检查异常项";
        Txt("Path").Text=string.IsNullOrEmpty(result.dingPath)?"未找到钉钉，可手动选择 DingTalk.exe":result.dingPath;
        Txt("Path").ToolTip=Txt("Path").Text;
        Busy(false);
    }
    async void Check(){
        if(busy)return;
        result=null;Busy(true);
        Txt("Hint").Text="正在检查当前电脑…";Txt("Path").Text="正在查找钉钉…";Txt("Details").Text="";
        try{
            Display(await Task.Run(()=>{Package.Extract(folder);return Package.Probe(folder,selected);}));
        }catch(Exception e){Txt("Hint").Text="自检未完成";Txt("Details").Text=e.Message;Txt("Path").Text="请检查后重新检测。";}
        finally{Busy(false);}
    }
    async void Apply(bool remove){
        if(busy)return;
        if(remove&&MessageBox.Show(this,"卸载本版本的程序、快捷方式和计划任务？配置、日志和本地打卡记录将保留。","卸载",MessageBoxButton.YesNo)!=MessageBoxResult.Yes)return;
        Busy(true);
        try{
            Txt("Hint").Text=remove?"正在卸载…":"正在安装并核对任务…";
            await Task.Run(()=>{
                if(!remove&&!Package.Local&&Package.InUse())throw new Exception("请右键单击任务栏托盘图标，选择「退出界面」，再更新或修复。");
                if(remove)Package.Remove();else Package.Deploy(result.dingPath);
            });
            if(remove)MessageBox.Show(this,"已卸载。保留的个人数据位于\n"+Package.Root);
            else {
                try{Process.Start(new ProcessStartInfo(Package.Binary){WorkingDirectory=Package.Root});}
                catch{MessageBox.Show(this,"安装成功。请从桌面快捷方式打开打卡助手。");}
            }
            Busy(false);Close();
        }catch(Exception e){Txt("Hint").Text=remove?"卸载未完成":"安装未完成";MessageBox.Show(this,e.Message,Title,MessageBoxButton.OK,MessageBoxImage.Warning);}
        finally{Busy(false);}
    }
}
class Portable {
    [STAThread]static void Main(string[] args){
        try{
            if(Package.Local && Package.Installed && !args.Contains("--check")){
                DesktopHost.Run(Package.Root,true);
                return;
            }
            bool owned;
            using(var mutex=new Mutex(true,@"Local\ClockDeskV2Setup",out owned)){
                if(!owned){MessageBox.Show("安装与自检窗口已经打开。");return;}
                var app=new Application();
                app.Run(new Installer());
            }
        }catch(Exception e){MessageBox.Show("操作未完成。\n"+e.Message,Product.Title,MessageBoxButton.OK,MessageBoxImage.Warning);}
    }
}
}
