// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Collections;
using System.Reflection;
using System.Windows.Threading;
using Xunit;

namespace GerbeePDF.Core.Tests;

[CollectionDefinition("Scanned template cache", DisableParallelization = true)]
public sealed class ScannedTemplateCacheCollection { }

/// <summary>实际 STA 模板队列的有界回归；不依赖 OCR、PDF 或模板当前是否能产生非空像素。</summary>
[Collection("Scanned template cache")]
public sealed class ScannedTemplateCacheTests
{
    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(15);
    private static readonly Type Support = typeof(ScannedTextEditSupport);
    private static readonly MethodInfo GetTemplate = Method("GetTemplate");
    private static IDictionary Cache => (IDictionary)Field("TemplateCache");
    private static IDictionary Pending => (IDictionary)Field("TemplatePending");
    private static object Queue => Field("TemplateQueue");

    [Fact]
    public void ColdKey_ConcurrentCallersShareOneJobAndCompleteWithTheDirectStaResult()
    {
        string text = "Invoice " + Guid.NewGuid().ToString("N")[..8];
        string key = Key(text, "Arial", false);
        Assert.False(Cache.Contains(key));
        using var worker = new PausedWorker();

        var calls = StartWaiters(text, false, 8);
        AssertOneQueuedJob(key, calls.Completion);
        Assert.Equal(ApartmentState.STA, ((Thread)Field("_templateWorkerThread")).GetApartmentState());
        worker.Release();

        var results = Complete(calls.Tasks);
        Assert.True(Cache.Contains(key));
        AssertEquivalent(RenderDirect(text, "Arial", false), results[0]);
        foreach (var result in results)
        {
            // null 的 single-flight 身份由上面的 pending/job 断言证明，不能把 Same(null, null) 当像素证明。
            if (results[0] is null) Assert.Null(result);
            else Assert.Same(results[0], result);
        }
        Assert.Same(results[0], Complete(StartCall(text, "arial", false).Result));
        Assert.True(SpinWait.SpinUntil(() => !Pending.Contains(key), Timeout), "完成后应移除自己的 pending");
    }

    [Fact]
    public void EmptyText_NullResultCompletesAllWaitersAndIsCached()
    {
        string key = Key(string.Empty, "Arial", true);
        using var worker = new PausedWorker();
        Cache.Remove(key);

        var calls = StartWaiters(string.Empty, true, 6);
        AssertOneQueuedJob(key, calls.Completion);
        worker.Release();

        Assert.All(Complete(calls.Tasks), Assert.Null);
        Assert.True(Cache.Contains(key), "null 也必须缓存，不能每次重新排队");
        Assert.Null(Cache[key]);
        Assert.Null(Complete(StartCall(string.Empty, "Arial", true).Result));
        Assert.True(SpinWait.SpinUntil(() => !Pending.Contains(key), Timeout));
        Assert.Empty(JobsFor(key));
    }

    [Fact]
    public void TextCase_DifferentKeysDoNotSharePendingJobsOrCacheEntries()
    {
        string text = "Invoice " + Guid.NewGuid().ToString("N")[..8];
        string upper = text.ToUpperInvariant();
        string key = Key(text, "Arial", false), upperKey = Key(upper, "Arial", false);
        using var worker = new PausedWorker();
        Assert.False(Cache.Contains(key));
        Assert.False(Cache.Contains(upperKey));

        var mixedCalls = StartWaiters(text, false, 3);
        var upperCalls = StartWaiters(upper, false, 3);
        Assert.NotSame(mixedCalls.Completion, upperCalls.Completion);
        AssertOneQueuedJob(key, mixedCalls.Completion);
        AssertOneQueuedJob(upperKey, upperCalls.Completion);
        worker.Release();

        var mixedResults = Complete(mixedCalls.Tasks);
        var upperResults = Complete(upperCalls.Tasks);
        Assert.True(Cache.Contains(key));
        Assert.True(Cache.Contains(upperKey), "大小写不同文字必须各自缓存，即使实际渲染结果都是 null");
        AssertEquivalent(RenderDirect(text, "Arial", false), mixedResults[0]);
        AssertEquivalent(RenderDirect(upper, "Arial", false), upperResults[0]);
    }

    private static (Task<object?>[] Tasks, object Completion) StartWaiters(string text, bool bold, int count)
    {
        string key = Key(text, "Arial", bold);
        var tasks = new List<Task<object?>>();
        object? shared = null;
        for (int i = 0; i < count; i++)
        {
            // 逐个等到真实调用阻塞，再启动下一个；worker 已暂停，所有调用的生命周期重叠。
            var call = StartCall(text, i % 2 == 0 ? "Arial" : "arial", bold);
            tasks.Add(call.Result);
            Assert.True(SpinWait.SpinUntil(() => Pending.Contains(key) &&
                (call.Thread.ThreadState & System.Threading.ThreadState.WaitSleepJoin) != 0, Timeout),
                "GetTemplate 应等待共享完成对象，而非挂起在其他阶段");
            object current = Pending[key]!;
            if (shared is null) shared = current;
            else Assert.Same(shared, current);
        }
        return (tasks.ToArray(), shared!);
    }

    private static (Thread Thread, Task<object?> Result) StartCall(string text, string family, bool bold, bool sta = false)
    {
        var completion = new TaskCompletionSource<object?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try
            {
                var method = sta ? Method("RenderTemplateOnSta") : GetTemplate;
                completion.TrySetResult(method.Invoke(null, [text, family, bold]));
            }
            catch (TargetInvocationException ex) { completion.TrySetException(ex.InnerException ?? ex); }
            catch (Exception ex) { completion.TrySetException(ex); }
            finally { if (sta) Dispatcher.CurrentDispatcher.InvokeShutdown(); }
        }) { IsBackground = true };
        if (sta) thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return (thread, completion.Task);
    }

    private static object? RenderDirect(string text, string family, bool bold) =>
        Complete(StartCall(text, family, bold, sta: true).Result);

    private static T Complete<T>(Task<T> task) => task.WaitAsync(Timeout).GetAwaiter().GetResult();
    private static object?[] Complete(Task<object?>[] tasks) => Complete(Task.WhenAll(tasks));
    private static string Key(string text, string family, bool bold) => $"{family.ToUpperInvariant()}|{bold}|{text}";
    private static MethodInfo Method(string name) => Support.GetMethod(name, BindingFlags.Static | BindingFlags.NonPublic)!;
    private static object Field(string name) => Support.GetField(name, BindingFlags.Static | BindingFlags.NonPublic)!.GetValue(null)!;
    private static object? JobField(object job, string name) => job.GetType().GetField(name)!.GetValue(job);
    private static Task CompletionTask(object completion) => (Task)completion.GetType().GetProperty("Task")!.GetValue(completion)!;
    private static object[] JobsFor(string key) => ((IEnumerable)Queue).Cast<object>()
        .Where(job => Equals(JobField(job, "Item1"), key)).ToArray();

    private static void AssertOneQueuedJob(string key, object completion)
    {
        Assert.Same(completion, Pending[key]);
        Assert.Same(completion, JobField(Assert.Single(JobsFor(key)), "Item5"));
        Assert.False(CompletionTask(completion).IsCompleted);
    }

    private static void AssertEquivalent(object? expected, object? actual)
    {
        if (expected is null) { Assert.Null(actual); return; }
        Assert.NotNull(actual);
        foreach (string name in new[] { "W", "H", "CapHeightAt100", "NaturalWidthAt100" })
            Assert.Equal(expected.GetType().GetProperty(name)!.GetValue(expected), actual!.GetType().GetProperty(name)!.GetValue(actual));
        Assert.Equal((float[])expected.GetType().GetProperty("Pixels")!.GetValue(expected)!,
            (float[])actual!.GetType().GetProperty("Pixels")!.GetValue(actual)!);
    }

    /// <summary>
    /// 反射投递一个真实 STA 渲染作业，用同步完成 continuation 暂停 worker，使待测作业留在原队列可供计数。
    /// 不改生产代码、不替换渲染器；所有等待有超时，失败或断言退出也会释放 worker。
    /// </summary>
    private sealed class PausedWorker : IDisposable
    {
        private readonly ManualResetEventSlim _entered = new(false);
        private readonly ManualResetEventSlim _release = new(false);
        private readonly string _key = "template-worker-gate-" + Guid.NewGuid().ToString("N");
        private readonly Task _continuation;

        public PausedWorker()
        {
            var completionType = Field("TemplatePending").GetType().GetGenericArguments()[1];
            object completion = Activator.CreateInstance(completionType, TaskCreationOptions.None)!;
            _continuation = CompletionTask(completion).ContinueWith(_ =>
            {
                _entered.Set();
                if (!_release.Wait(Timeout)) throw new TimeoutException("模板队列测试必须及时释放 STA worker");
            }, CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
            Method("EnsureTemplateWorker").Invoke(null, null);
            var jobType = Queue.GetType().GetGenericArguments()[0];
            object job = Activator.CreateInstance(jobType, _key, "H", "Arial", false, completion)!;
            Queue.GetType().GetMethod("Add", [jobType])!.Invoke(Queue, [job]);
            Assert.True(_entered.Wait(Timeout), "专用 STA worker 应完成协调作业并暂停");
        }

        public void Release() => _release.Set();

        public void Dispose()
        {
            Release();
            _continuation.WaitAsync(Timeout).GetAwaiter().GetResult();
            Cache.Remove(_key);
            _entered.Dispose();
            _release.Dispose();
        }
    }
}
