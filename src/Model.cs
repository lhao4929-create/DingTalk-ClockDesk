using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Globalization;
using System.Web.Script.Serialization;
using System.Collections.Generic;
using System.Threading;
using System.Xml.Linq;
using Map = System.Collections.Generic.Dictionary<string,object>;

namespace ClockDesk {
class Plan {
    public string Id, Name, Time;
    public bool Arrival;
    public int Early;
    public int First, Last, Trigger, Retry;
    public static string At(int sec) {
        return DateTime.Today.AddSeconds(sec).ToString("HH:mm:ss",CultureInfo.InvariantCulture);
    }
    public void Calculate(bool random,int early,int late,int offset,int prep,int window) {
        DateTime dt;
        if (!DateTime.TryParseExact(Time,"HH:mm",CultureInfo.InvariantCulture,DateTimeStyles.None,out dt))
            throw new Exception(Name+"请输入 24 小时制时间，例如 09:30。");
        int start = dt.Hour*3600 + dt.Minute*60;
        First = Last = start-Early+offset;
        if (random) {
            First = start-(Arrival?early:0);
            Last = start+(Arrival?-Math.Min(early,5):late);
        }
        Trigger = (int)Math.Floor((First-prep)/60.0)*60;
        Retry = ((random && Arrival ? start : Last)+90)/60*60;
        if (Trigger<0 || Retry>=86400 || Last>=86400 || Last>=start+window)
            throw new Exception(Name+"的执行时间超出当天或打卡窗口，请调整时间或缩短偏移。");
    }
}

class Settings {
    public static readonly string DefaultRoot=AppDomain.CurrentDomain.BaseDirectory;
    public string Root, FileName, Original;
    public Map Raw;
    public bool Random, Running, Dry, Quiet;
    public int Early, Late, Prep, Offset, Window;
    public List<Plan> Plans=new List<Plan>();
    public HashSet<int> Days;
    public SortedSet<string> Holidays, Extra;
    public static string Day(DateTime d){ return d.ToString("yyyy-MM-dd",CultureInfo.InvariantCulture); }
    static int Num(Map data,string key,int fallback) {
        return data.ContainsKey(key) && data[key]!=null ? Convert.ToInt32(data[key]) : fallback;
    }
    static JavaScriptSerializer Json(){return new JavaScriptSerializer();}
    internal static string ReadConfig(string path){
        // A dashboard refresh must not block an atomic configuration replacement.
        using(var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read|FileShare.Delete))
        using(var reader=new StreamReader(stream,Encoding.UTF8)) return reader.ReadToEnd();
    }
    static string Name(Map p) {
        switch ((string)p["id"]) {
            case "am-in":return "上午上班";
            case "am-out":return "上午下班";
            case "pm-in":return "下午上班";
            case "pm-out":return "下午下班";
            default:return Convert.ToString(p["label"]);
        }
    }
    public Settings(string root) {
        Root=root;
        FileName=Path.Combine(root,@"config\settings.json");
        Original=ReadConfig(FileName);
        Raw=Json().Deserialize<Map>(Original);
        Running=(bool)Raw["enabled"]; Dry=(bool)Raw["dryRun"];
        Quiet=!Raw.ContainsKey("quietMode") || Raw["quietMode"]==null || (bool)Raw["quietMode"];
        var r=(Map)Raw["randomize"];
        Random=(bool)r["enabled"];
        Early=Num(r,"inEarlyMaxSeconds",300); if(Early==0) Early=300;
        Late=Num(r,"outLateMaxSeconds",300); if(Late==0) Late=300;
        Prep=Num(Raw,"prepLeadSeconds",90); Offset=Num(Raw,"offsetSeconds",2); Window=Num(Raw,"windowSeconds",300);
        Days=new HashSet<int>(((System.Collections.IList)Raw["workdays"]).Cast<object>().Select(x=>Convert.ToInt32(x)));
        if(Days.Count==0) Days.UnionWith(Enumerable.Range(0,7));
        Holidays=new SortedSet<string>(((System.Collections.IList)Raw["holidays"]).Cast<string>());
        Extra=new SortedSet<string>(((System.Collections.IList)Raw["extraWorkdays"]).Cast<string>());
        foreach(Map p in (System.Collections.IList)Raw["punches"]) {
            Plans.Add(new Plan { Id=(string)p["id"], Name=Name(p),Time=(string)p["time"],
                Arrival=(string)p["expect"]=="in",Early=Num(p,"advanceSeconds",0) });
        }
        Calculate();
    }
    public void Calculate() {
        if(Days.Count==0) throw new Exception("请至少保留一个工作日。原脚本会把空排班当作每天打卡。");
        for(int i=0;i<Plans.Count;i++){
            var p=Plans[i];
            p.Calculate(Random,Early,Late,Offset,Prep,Window);
            if(i>0 && Plans[i-1].Last>=p.Trigger)
                throw new Exception(Plans[i-1].Name+"和"+p.Name+"的时间顺序有误或间隔太短，请调整。");
        }
    }
    public string Serialize(){
        Calculate();
        var data=Json().Deserialize<Map>(Original);
        data["enabled"]=Running;
        data["quietMode"]=Quiet;
        var rand=(Map)data["randomize"];
        rand["enabled"]=Random; rand["inEarlyMaxSeconds"]=Early; rand["outLateMaxSeconds"]=Late;
        data["workdays"]=Days.OrderBy(x=>x).ToArray();
        data["holidays"]=Holidays.ToArray();
        int i=0;
        foreach(Map p in (System.Collections.IList)data["punches"]){
            var item=Plans[i++]; p["time"]=item.Time; p["advanceSeconds"]=item.Early;
            var label=p.ContainsKey("label")?Convert.ToString(p["label"]):"";
            if(label.Contains("\uFFFD") || (label.Contains("??") && label.Trim('?', ' ').Length==0))
                p["label"]=Name(p);
        }
        return Json().Serialize(data);
    }
    public List<Plan> Changed(Settings old){
        return Plans.Where((p,i)=>p.Trigger!=old.Plans[i].Trigger || p.Retry!=old.Plans[i].Retry ||
            p.Time!=old.Plans[i].Time || p.First!=old.Plans[i].First || p.Last!=old.Plans[i].Last).ToList();
    }
    public bool Rest(DateTime d){ return Holidays.Contains(Day(d)) || (!Extra.Contains(Day(d)) && !Days.Contains((int)d.DayOfWeek)); }
}

interface IUpdate {
    void Apply();
    void Undo();
}
class TaskEdit : IUpdate {
    readonly dynamic folder;
    readonly string name, prior, next, account;
    string written;
    public static string Rewrite(string xml,Plan p,string runner) {
        var doc=XDocument.Parse(xml);
        XNamespace ns=doc.Root.Name.Namespace;
        var action=doc.Root.Element(ns+"Actions").Elements().Single();
        string args=(string)action.Element(ns+"Arguments")??"";
        if(action.Name.LocalName!="Exec" || args.IndexOf(runner,StringComparison.OrdinalIgnoreCase)<0 ||
           !args.TrimEnd().EndsWith("-Slot "+p.Id,StringComparison.OrdinalIgnoreCase))
            throw new Exception("计划任务指向了其他脚本，已停止保存。");
        var triggers=doc.Root.Element(ns+"Triggers").Elements().ToArray();
        if(triggers.Length!=2 || triggers.Any(t=>t.Name.LocalName!="CalendarTrigger" || t.Element(ns+"ScheduleByDay")==null))
            throw new Exception("计划任务的触发方式已改变，无法安全调整。");
        int i=0;
        foreach(var t in triggers) {
            var start=t.Element(ns+"StartBoundary");
            start.Value=TaskRegistration.NextBoundary(Plan.At(i++==0?p.Trigger:p.Retry));
        }
        var desc=doc.Descendants(ns+"Description").FirstOrDefault();
        if(desc!=null) desc.Value="钉钉自动打卡 · "+p.Name+" "+p.Time+"（含补跑）";
        return doc.ToString(SaveOptions.DisableFormatting);
    }
    dynamic IdleTask(){
        dynamic task=folder.GetTask(name);
        int state=(int)task.State;
        if(state==2 || state==4) throw new Exception(name+" 已排队或正在执行，请稍后再修改打卡时间。");
        if(state!=1 && state!=3) throw new Exception("无法确认 "+name+" 是否空闲。");
        return task;
    }
    public TaskEdit(object root,string path,Plan p) {
        folder=root; name="DingTalkAutoClock_"+p.Id;
        dynamic task=IdleTask();
        prior=task.Xml;
        next=Rewrite(prior,p,Path.Combine(path,"Start-AutoClock.ps1"));
        account=task.Definition.Principal.UserId;
        if((int)task.Definition.Principal.LogonType!=3)
            throw new Exception("任务登录方式已改变，已停止保存。");
    }
    void Register(string xml,string expected,bool rollback) {
        string current=IdleTask().Xml;
        if(current!=expected) throw new Exception(name+" 已被其他程序修改，请重新读取。");
        // TASK_UPDATE, TASK_LOGON_INTERACTIVE_TOKEN. Do not create or run tasks.
        folder.RegisterTask(name,xml,4,account,null,3,null);
        // Registration may succeed even if the following readback fails.
        written=rollback?null:xml;
        string actual=folder.GetTask(name).Xml;
        if(!rollback) written=actual;
        if(!Times(actual).SequenceEqual(Times(xml))) throw new Exception(name+" 的触发时间未通过复核。");
    }
    static IEnumerable<string> Times(string xml){
        return XDocument.Parse(xml).Descendants().Where(x=>x.Name.LocalName=="StartBoundary")
            .Select(x=>x.Value.Substring(11,5)).OrderBy(x=>x);
    }
    public void Apply(){ Register(next,prior,false); }
    public void Undo(){ if(written!=null) Register(prior,written,true); }
    public static List<IUpdate> Prepare(string path,List<Plan> changes){
        if(changes.Count==0) return new List<IUpdate>();
        try{
            dynamic svc=Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service"));
            svc.Connect();
            object folder=svc.GetFolder(@"\");
            return changes.Select(p=>(IUpdate)new TaskEdit(folder,path,p)).ToList();
        }catch(Exception ex){ throw new Exception("无法读取对应的 Windows 计划任务，配置未修改。请确认当前账户能访问原打卡任务。\n"+ex.Message); }
    }
}
class Store {
    public static string Save(Settings s, Func<string,List<Plan>,List<IUpdate>> prepare){
        using(var m=new Mutex(false,@"Local\DingTalkClockDeskSave")){
            try { if(!m.WaitOne(0)) throw new Exception("另一个窗口正在保存，请稍后重试。"); }
            catch(AbandonedMutexException){}
            try { return Commit(s,prepare); } finally {m.ReleaseMutex();}
        }
    }
    static string Commit(Settings s,Func<string,List<Plan>,List<IUpdate>> prepare){
        var old=new Settings(s.Root);
        if(old.Original!=s.Original) throw new Exception("配置已被其他程序修改，请重新读取后再编辑。");
        var content=s.Serialize();
        if(content==old.Serialize())return "当前设置没有变化";
        var changes=s.Changed(old);
        var edits=changes.Count==0 ? new List<IUpdate>() : prepare(s.Root,changes);
        string dir=Path.GetDirectoryName(s.FileName);
        string tmp=Path.Combine(dir,Guid.NewGuid().ToString("N")+".tmp");
        string backup=Path.Combine(dir,"backups","settings-"+DateTime.Now.ToString("yyyyMMdd-HHmmss-fffffff",CultureInfo.InvariantCulture)+".json");
        Directory.CreateDirectory(Path.GetDirectoryName(backup));
        var pending=new Stack<IUpdate>();
        try{
            File.WriteAllText(tmp,content,new UTF8Encoding(false));
            foreach(var edit in edits){ pending.Push(edit); edit.Apply(); }
            if(Settings.ReadConfig(s.FileName)!=s.Original) throw new Exception("原配置已变动，请重新读取。");
            File.Replace(tmp,s.FileName,backup);
        }catch(Exception ex){
            var failures=new List<string>();
            while(pending.Count>0) try{pending.Pop().Undo();}catch(Exception undo){failures.Add(undo.Message);}
            string warning=failures.Count==0?"":"\n部分任务未能还原，请检查 Windows 任务计划程序。\n"+String.Join("\n",failures);
            throw new Exception("保存失败，未写入新配置。\n"+ex.Message+warning,ex);
        }finally{ try{if(File.Exists(tmp))File.Delete(tmp);}catch{} }
        return edits.Count==0?"已保存设置，原配置已备份":"已保存并核对 "+edits.Count+" 个计划任务，原配置已备份";
    }
}
}
