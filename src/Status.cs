using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Web.Script.Serialization;

namespace ClockDesk {
class SlotStatus {
    public string Id,Name,Time,State,Stamp="—",Detail;
    public int Tone;
    public SlotStatus Show(string state,int tone,string detail) {
        State=state; Tone=tone; Detail=detail;
        return this;
    }
}

class Snapshot {
    public Settings Config;
    public DateTime Now;
    public bool Ding,Stale,Rest;
    public string TaskText,TaskDetail,Error="";
    public int TaskTone;
    public List<SlotStatus> Slots;

    internal class Record {
        public string status { get; set; }
        public string at { get; set; }
        public string note { get; set; }
        public SlotStatus Apply(SlotStatus slot,DateTime day) {
            if(!string.IsNullOrEmpty(at)) {
                DateTime stamp;
                if(!DateTime.TryParseExact(at,"yyyy-MM-dd HH:mm:ss",CultureInfo.InvariantCulture,
                    DateTimeStyles.None,out stamp) || stamp.Date!=day.Date)
                    return slot.Show("待核实",2,"记录时间异常");
                slot.Stamp=stamp.ToString("HH:mm:ss",CultureInfo.InvariantCulture);
            }
            if(status=="ok") return slot.Show("已打卡",1,(note??"").Contains("未点击")?"钉钉已显示打卡":"本地已确认");
            if(status=="fail"){
                if((note??"").Contains("待核实") || (note??"").Contains("点击后"))return slot.Show("待核实",2,note);
                return slot.Show("未打卡",3,string.IsNullOrWhiteSpace(note)?"脚本执行失败":note.Trim());
            }
            return slot.Show("待核实",2,"未知记录状态");
        }
    }
    internal static Dictionary<string,Dictionary<string,Record>> History(string root) {
        string text=Settings.ReadConfig(Path.Combine(root,"state.json"));
        return new JavaScriptSerializer().Deserialize<Dictionary<string,Dictionary<string,Record>>>(text);
    }
    Dictionary<string,Record> records;
    enum Job { Missing=-1, Unknown, Disabled, Queued, Ready, Running }
    readonly Dictionary<string,Job> jobs=new Dictionary<string,Job>();

    public static Snapshot Read(string root,DateTime now,Snapshot cached) {
        var s=new Snapshot { Now=now, Config=new Settings(root) };
        s.Rest=s.Config.Rest(now);
        var processes=Process.GetProcessesByName("DingTalk");
        s.Ding=processes.Length>0;
        foreach(var process in processes) process.Dispose();
        s.ReadTasks();
        s.ReadRecords(cached);
        s.Slots=s.Config.Plans.Select(s.Describe).ToList();
        return s;
    }

    void ReadRecords(Snapshot cached) {
        // Older runners may overwrite the file in place.
        for(int attempt=0;attempt<3;attempt++) {
            try {
                var history=History(Config.Root);
                if(history==null) throw new InvalidDataException();
                if(!history.TryGetValue(Settings.Day(Now),out records)) records=new Dictionary<string,Record>();
                if(records==null) throw new InvalidDataException();
                return;
            } catch(Exception) {
                if(attempt<2) Thread.Sleep(65);
            }
        }
        Stale=true;
        if(cached!=null && cached.Now.Date==Now.Date &&
            string.Equals(cached.Config.Root,Config.Root,StringComparison.OrdinalIgnoreCase))
            records=cached.records;
        Error=records==null?"暂时无法读取本地打卡记录":"暂时无法刷新，显示今天上次读取的记录";
    }

    SlotStatus Describe(Plan p) {
        var slot=new SlotStatus { Id=p.Id, Name=p.Name, Time=p.Time };
        if(records==null) return slot.Show("读取失败",2,"本地记录不可用");
        Record rec;
        if(records.TryGetValue(p.Id,out rec)) {
            if(rec==null) return slot.Show("待核实",2,"记录不完整");
            return rec.Apply(slot,Now);
        }
        if(Rest) return slot.Show("休息",0,"今天无需打卡");
        Job job=jobs[p.Id];
        if(job==Job.Running) return slot.Show("执行中",4,"正在等待执行结果");
        var deadline=TimeSpan.ParseExact(p.Time,@"hh\:mm",CultureInfo.InvariantCulture).TotalSeconds+Config.Window;
        if(Now.TimeOfDay.TotalSeconds>deadline) return slot.Show("待核实",2,"未找到本地记录");
        if(!Config.Running || Config.Dry) return slot.Show("已暂停",0,Config.Dry?"试运行模式":"自动打卡已关闭");
        if(job==Job.Disabled || job==Job.Missing) return slot.Show("已暂停",2,
            job==Job.Missing?"缺少计划任务":"计划任务已停用");
        return slot.Show("待打卡",4,job==Job.Queued?"任务排队中":
            Now.TimeOfDay.TotalSeconds>=p.First?"已到打卡时段":"尚未到打卡时间");
    }

    static void Release(object obj) {
        if(obj!=null && Marshal.IsComObject(obj)) Marshal.ReleaseComObject(obj);
    }
    static Job Query(object folder,string id) {
        dynamic task=null;
        try {
            task=((dynamic)folder).GetTask("DingTalkAutoClock_"+id);
            return (bool)task.Enabled?(Job)(int)task.State:Job.Disabled;
        } catch(Exception ex) {
            return ex.HResult==unchecked((int)0x80070002)?Job.Missing:Job.Unknown;
        } finally { Release((object)task); }
    }
    void ReadTasks() {
        dynamic service=null;
        object folder=null;
        var detail=new List<string>();
        var labels=new[]{"未找到","未能读取","已停用","排队中","已启用","执行中"};
        try {
            service=Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service"));
            service.Connect();
            folder=service.GetFolder(@"\");
            foreach(var p in Config.Plans) {
                Job job=jobs[p.Id]=Query(folder,p.Id);
                detail.Add(p.Name+"  "+labels[(int)job+1]);
            }
        } catch(Exception ex) {
            foreach(var p in Config.Plans) jobs[p.Id]=Job.Unknown;
            TaskText="未能读取"; TaskTone=2;
            TaskDetail="无法读取 Windows 计划任务。\n"+ex.Message;
            return;
        } finally {
            Release(folder); Release((object)service);
        }
        TaskDetail=string.Join("\n",detail);
        int missing=jobs.Values.Count(j=>j==Job.Missing);
        int disabled=jobs.Values.Count(j=>j==Job.Disabled);
        if(jobs.ContainsValue(Job.Unknown)) { TaskText="未能读取"; TaskTone=2; }
        else if(missing>0) { TaskText="缺少 "+missing+" 项"; TaskTone=3; }
        else if(disabled>0) { TaskText=disabled+" 项已停用"; TaskTone=2; }
        else if(jobs.ContainsValue(Job.Running)) { TaskText="执行中"; TaskTone=4; }
        else if(jobs.ContainsValue(Job.Queued)) { TaskText="排队中"; TaskTone=4; }
        else { TaskText=jobs.Count+" 项已启用"; TaskTone=1; }
    }
}
}
