using System;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Linq;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Reflection;
using System.Collections.Generic;
using System.Xml.Linq;
namespace ClockDesk {
class IsolatedScheduler {
    internal const string Sid="S-1-5-21-111-222-333-1000";
    internal readonly Dictionary<string,string> Tasks=new Dictionary<string,string>();
    internal string Denied,Busy;
    public object GetTask(string name){
        string xml;
        if(!Tasks.TryGetValue(name,out xml))throw new FileNotFoundException();
        return new{State=Busy==name?4:3,Xml=xml,Definition=new{Principal=new{UserId=Sid,LogonType=3}}};
    }
    public void RegisterTask(string name,string xml,int flag,string user,object pwd,int logon,object sddl){
        if(name==Denied)throw new UnauthorizedAccessException("denied");
        if((Tasks.ContainsKey(name)?4:2)!=flag || user!=Sid || pwd!=null || logon!=3)throw new Exception("bad registration");
        var task=XElement.Parse(xml);
        XNamespace ns=task.Name.Namespace;
        if(task.Element(ns+"Triggers").Elements().Count()!=(name.EndsWith("Preflight")?1:2))throw new Exception("bad triggers");
        if(!task.Descendants(ns+"Arguments").First().Value.Contains(AppDomain.CurrentDomain.BaseDirectory))throw new Exception("wrong root");
        Tasks[name]=xml;
    }
    public void DeleteTask(string name,int flag){
        if(name==Denied)throw new UnauthorizedAccessException("denied");
        if(flag!=0||!Tasks.Remove(name))throw new Exception("bad deletion");
    }
    internal void Install(Settings cfg){TaskRegistration.Change(this,cfg.Root,cfg,Sid,@"HOST\Test");}
    internal void Remove(string root){TaskRegistration.Change(this,root,null,Sid,@"HOST\Test");}
}
static class SchedulerCheck {
    internal static void Run(string path){
        var scheduler = new IsolatedScheduler();
        var cfg = new Settings(path);
        if(cfg.Running || !cfg.Quiet || cfg.Plans.Count!=4)throw new Exception("Unsafe initial settings");
        scheduler.Denied="DingTalkAutoClock_pm-in";
        try {scheduler.Install(cfg);throw new Exception("Permission check missing");}
        catch(Exception error){if(!error.Message.Contains("denied") || scheduler.Tasks.Count!=0)throw;}
        scheduler.Denied=null;
        scheduler.Install(cfg);
        if(scheduler.Tasks.Count!=5)throw new Exception("Expected five tasks");
        var name="DingTalkAutoClock_am-in";
        var before=scheduler.Tasks[name];
        scheduler.Tasks[name]=before.Replace(path,@"X:\another-folder\");
        try{scheduler.Remove(path);throw new Exception("Foreign task removed");}
        catch(Exception error){if(!error.Message.Contains("冲突") || scheduler.Tasks.Count!=5)throw;}
        scheduler.Tasks[name]=before;
        scheduler.Busy=name;
        try{scheduler.Remove(path);throw new Exception("Running task removed");}
        catch(Exception error){if(!error.Message.Contains("执行") || scheduler.Tasks.Count!=5)throw;}
        scheduler.Busy=null;
        cfg.Plans[0].Time="09:40";
        Store.Save(cfg,(r,plans)=>plans.Select(p=>(IUpdate)new TaskEdit(scheduler,r,p)).ToList());
        if(!scheduler.Tasks[name].Contains("T09:34:00") || !scheduler.Tasks[name].Contains("T09:41:00"))
            throw new Exception("Schedule update failed");
        scheduler.Remove(path);
        if(scheduler.Tasks.Count!=0)throw new Exception("Removal failed");
        Console.WriteLine("PASS task registration, rollback, conflict protection, rescheduling and removal");
    }
}
}
