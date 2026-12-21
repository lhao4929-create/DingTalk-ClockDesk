using System;
using System.IO;

namespace ClockDesk {
    // The GUI and the compiler never register tasks implicitly.
    internal static class TaskCommand {
        public static int Main(string[] args) {
            if (args.Length!=1 || (args[0]!="register" && args[0]!="remove")) {
                Console.WriteLine("ClockDesk.Tasks.exe register   注册或更新本目录的任务");
                Console.WriteLine("ClockDesk.Tasks.exe remove     移除本目录的任务，保留配置和历史");
                return 2;
            }
            try {
                var root=Settings.DefaultRoot;
                if(args[0]=="remove"){
                    TaskRegistration.Uninstall(root);
                    Console.WriteLine("本目录对应的计划任务已移除。");
                }else{
                    foreach(string file in new[]{"Start-AutoClock.ps1","Test-ClockWindow.ps1",
                        @"lib\ClockCore.ps1",@"lib\Notify.ps1",@"lib\Client.ps1"})
                        if(!File.Exists(Path.Combine(root,file)))throw new IOException("缺少文件 "+file);
                    var cfg=new Settings(root);
                    if(cfg.Running)throw new InvalidOperationException("请先在今日概览中暂停自动打卡，再注册计划任务。");
                    TaskRegistration.Install(cfg);
                    Console.WriteLine("已核对 4 个节点和 1 个预检任务。自动打卡仍处于暂停状态。");
                }
                return 0;
            }catch(Exception ex){
                Console.Error.WriteLine(ex.Message);
                return 1;
            }
        }
    }
}
