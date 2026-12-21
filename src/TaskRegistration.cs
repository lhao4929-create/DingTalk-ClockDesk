using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Xml.Linq;

namespace ClockDesk {
internal static class TaskRegistration {
    static readonly string[] Ids={"am-in","am-out","pm-in","pm-out","Preflight"};
    static readonly XNamespace Ns="http://schemas.microsoft.com/windows/2004/02/mit/task";
    static readonly string PowerShell=Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe");
    static bool Same(string a,string b){return string.Equals(a,b,StringComparison.OrdinalIgnoreCase);}
    static XElement E(string name,params object[] children){return new XElement(Ns+name,children);}
    internal static string NextBoundary(string time) {
        var now=DateTime.Now;
        var start=now.Date+TimeSpan.Parse(time,CultureInfo.InvariantCulture);
        if(start<=now) start=start.AddDays(1);
        return start.ToString("yyyy-MM-dd'T'HH:mm:ss",CultureInfo.InvariantCulture);
    }

    sealed class Job {
        internal string Name,Args,Before,After,Desired;
        internal string[] Times;
        internal Job(string folder,string id,Settings cfg,string sid){
            Name="DingTalkAutoClock_"+id;
            string runner=Path.Combine(Path.GetFullPath(folder),"Start-AutoClock.ps1");
            Args="-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File \""+runner+"\" "+
                 (id=="Preflight"?"-Preflight":"-Slot "+id);
            if(cfg==null)return;
            var p=cfg.Plans.SingleOrDefault(x=>x.Id==id);
            Times=p==null?new[]{"09:15:00"}:new[]{Plan.At(p.Trigger),Plan.At(p.Retry)};
            string desc=p==null?"每日预检":"打卡 "+p.Name+" "+p.Time+"（含补跑）";
            Desired=E("Task",new XAttribute("version","1.2"),
                E("RegistrationInfo",E("Description","钉钉自动打卡 · "+desc)),
                E("Triggers",Times.Select(Daily)),
                E("Principals",E("Principal",new XAttribute("id","Author"),E("UserId",sid),
                    E("LogonType","InteractiveToken"),E("RunLevel","LeastPrivilege"))),
                E("Settings",E("MultipleInstancesPolicy","IgnoreNew"),E("DisallowStartIfOnBatteries",false),
                    E("StopIfGoingOnBatteries",false),E("StartWhenAvailable",true),E("Enabled",true),
                    E("WakeToRun",true),E("ExecutionTimeLimit","PT30M"),
                    E("RestartOnFailure",E("Interval","PT1M"),E("Count",2))),
                E("Actions",new XAttribute("Context","Author"),E("Exec",E("Command",PowerShell),E("Arguments",Args)))
            ).ToString(SaveOptions.DisableFormatting);
        }
        static XElement Daily(string time){
            return E("CalendarTrigger",E("StartBoundary",NextBoundary(time)),
                E("Enabled",true),E("ScheduleByDay",E("DaysInterval",1)));
        }
        internal void Check(string xml,string sid,string account,bool verify){
            var task=XElement.Parse(xml);
            var exec=task.Element(Ns+"Actions").Elements().SingleOrDefault();
            var user=task.Element(Ns+"Principals").Elements().Single();
            var uid=(string)user.Element(Ns+"UserId");
            if(exec==null || exec.Name!=Ns+"Exec" || !Same((string)exec.Element(Ns+"Command"),PowerShell)
                || !Same((string)exec.Element(Ns+"Arguments"),Args)
                || !(Same(uid,sid)||Same(uid,account)) || (string)user.Element(Ns+"LogonType")!="InteractiveToken"
                || ((string)user.Element(Ns+"RunLevel")??"LeastPrivilege")!="LeastPrivilege")
                throw new Exception(Name+" 与其他目录、账号或程序的任务冲突，已停止操作。");
            if(!verify)return;
            var triggers=task.Element(Ns+"Triggers").Elements().ToArray();
            if((bool?)task.Element(Ns+"Settings").Element(Ns+"Enabled")==false ||
                triggers.Any(t=>t.Name!=Ns+"CalendarTrigger" || (bool?)t.Element(Ns+"Enabled")==false ||
                    t.Element(Ns+"ScheduleByDay")==null || ((int?)t.Element(Ns+"ScheduleByDay").Element(Ns+"DaysInterval")??1)!=1) ||
                !triggers.Select(t=>t.Element(Ns+"StartBoundary").Value.Substring(11,8)).OrderBy(x=>x)
                    .SequenceEqual(Times.OrderBy(x=>x)))throw new Exception(Name+" 的触发时间或启用状态未通过复核。");
        }
    }
    static string Read(dynamic folder,string name){
        dynamic task;
        try{task=folder.GetTask(name);}
        catch(COMException e){if(e.ErrorCode==unchecked((int)0x80070002))return null;throw;}
        catch(FileNotFoundException){return null;}
        int state=(int)task.State;
        if(state==2 || state==4)throw new Exception(name+" 正在执行或排队，请稍后重试。");
        if(state!=1 && state!=3)throw new Exception("无法确认 "+name+" 是否空闲。");
        return (string)task.Xml;
    }
    // CREATE and UPDATE are separate: a newly appeared task must never be overwritten.
    static void Write(dynamic folder,string name,string expected,string xml,string sid){
        if(Read((object)folder,name)!=expected)throw new Exception(name+" 已被其他程序修改，请重新检查。");
        if(xml==null)folder.DeleteTask(name,0);
        else folder.RegisterTask(name,xml,expected==null?2:4,sid,null,3,null);
    }
    internal static void Change(object folder,string root,Settings cfg,string sid,string account){
        var jobs=Ids.Select(id=>new Job(root,id,cfg,sid)).ToArray();
        var pending=new Stack<Job>();
        try{
            foreach(var job in jobs){
                job.Before=Read(folder,job.Name);
                if(job.Before!=null)job.Check(job.Before,sid,account,false);
            }
            foreach(var job in jobs){
                if(job.Desired==null && job.Before==null)continue;
                Write(folder,job.Name,job.Before,job.Desired,sid);
                job.After=job.Desired;
                pending.Push(job);
                var actual=Read(folder,job.Name);
                if(cfg==null){
                    if(actual!=null)throw new Exception(job.Name+" 未能删除。");
                }else{
                    if(actual==null)throw new Exception(job.Name+" 未能创建。");
                    job.Check(actual,sid,account,false);
                    job.After=actual;
                    job.Check(actual,sid,account,true);
                }
            }
        }catch(Exception e){
            var failures=new List<string>();
            foreach(var job in pending){
                try{Write(folder,job.Name,job.After,job.Before,sid);}
                catch{failures.Add(job.Name);}
            }
            string warning=failures.Count==0?"":"\n以下任务未能还原，请检查任务计划程序："+string.Join("、",failures);
            throw new Exception("计划任务操作未完成。\n"+e.Message+warning,e);
        }
    }
    static void Run(string root,Settings cfg){
        object folder;
        try{
            dynamic service=Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service"));
            service.Connect();
            folder=service.GetFolder(@"\");
        }catch(Exception e){throw new Exception("无法连接 Windows 任务计划程序，请检查服务和当前账户权限。\n"+e.Message,e);}
        using(var who=WindowsIdentity.GetCurrent())Change(folder,root,cfg,who.User.Value,who.Name);
    }
    public static void Install(Settings config){
        if(config.Plans.Count!=4 || Ids.Take(4).Any(id=>!config.Plans.Any(p=>p.Id==id)))
            throw new Exception("配置缺少标准的四个打卡节点，请检查排班。");
        config.Calculate();
        Run(config.Root,config);
    }
    public static void Uninstall(string root){Run(root,null);}
}
}
