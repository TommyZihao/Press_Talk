# 测试

在仓库根目录执行。以下命令只检查 Swift 代码，不打开窗口、不模拟按键。

```sh
swiftc -swift-version 5 -typecheck Keys.swift Input.swift Tests/main.swift
swiftc -swift-version 5 -typecheck Keys.swift Input.swift Tests/KeyCase/main.swift
swiftc -swift-version 5 -typecheck Keys.swift Input.swift Tests/Panel/main.swift
swiftc -swift-version 5 -typecheck Keys.swift Input.swift CodexFocus.swift Tests/Browser/main.swift
swiftc -swift-version 5 -typecheck Clipboard.swift Corrections.swift Tests/Clipboard/main.swift
swiftc -swift-version 5 -typecheck Input.swift Tests/Lark/main.swift
swiftc -swift-version 5 -typecheck Keys.swift Input.swift WeChat.swift Tests/WeChat/main.swift
swiftc -swift-version 5 -typecheck Tests/Try/main.swift
```

## 剪贴板

在独立的临时剪贴板上测试中文、表情符号、纠错、连续复制、关闭开关和无效结果，不读写系统通用剪贴板。

```sh
mkdir -p .build
swiftc -swift-version 5 Clipboard.swift Corrections.swift Tests/Clipboard/main.swift -o .build/test-clipboard
.build/test-clipboard
```

## 飞书输入校验

以下测试用模拟的光标位置、文本范围和发送按钮状态验证空聊天框的首次输入，不会打开飞书或发送消息。覆盖中文、长句、表情符号、隐藏字符、同长度错字、输入不完整、选区变化和范围查询失败。

```sh
mkdir -p .build
swiftc -swift-version 5 Input.swift Tests/Lark/main.swift -o .build/test-lark
.build/test-lark
```

## 纠错和语音测试

以下命令不使用麦克风或真实输入框。词表测试不改动本机偏好设置。语音测试需要系统已安装普通话声音和识别模型，若本机的中文声音名称不同，请把 `Tingting` 换成本机可用的名称。

```sh
mkdir -p .build
swiftc -swift-version 5 Corrections.swift Tests/Corrections/main.swift -o .build/test-corrections
.build/test-corrections
say -v Tingting -o .build/sample.aiff "语音输入可以实现低延迟"
swiftc -swift-version 5 -parse-as-library -O SpeechEngine.swift Tests/Speech/main.swift -o .build/test-speech
.build/test-speech .build/sample.aiff
```

语音测试按原速传入不超过 30 秒的音频，分别打印标准和极速模式的原始识别结果及最后一帧到最终文字的耗时，随后测试静音门限。请只使用合成语音。此处不包含麦克风停机、词表纠错、写入和回车的耗时。

## 窗口测试

以下命令会打开前台窗口。请保存手头的工作，切到英文输入法，逐个运行测试，期间保持测试窗口处于前台。macOS 可能要求为测试程序或终端授予「设备控制和数据访问」权限。程序以退出码 0 表示通过，非 0 表示未通过或参数无效。

```sh
mkdir -p .build
swiftc -swift-version 5 Keys.swift Input.swift Tests/main.swift -o .build/test-input
swiftc -swift-version 5 Keys.swift Input.swift Tests/KeyCase/main.swift -o .build/test-keys
swiftc -swift-version 5 Keys.swift Input.swift Tests/Panel/main.swift -o .build/test-panel
swiftc -swift-version 5 Keys.swift Input.swift CodexFocus.swift Tests/Browser/main.swift -o .build/test-browser
swiftc -swift-version 5 Keys.swift Input.swift WeChat.swift Tests/WeChat/main.swift -o .build/test-wechat-local
swiftc -swift-version 5 Tests/Try/main.swift -o .build/test-voice
```

- `.build/test-input` 在自己的窗口中检查文字插入、回车、切换焦点、拒绝密码框和输入斜杠。
- `.build/test-panel` 用两个本地进程模拟键盘焦点和前台应用分离的搜索框，检查中文输入、搜索词标点、短按斜杠、切换焦点和关闭面板后目标失效。测试不会打开真实搜索结果或向其他应用发回车。
- `.build/test-wechat-local` 检查微信的两个系统焦点属性均无值时可识别组合键，查询失败、安全输入及其他应用不可借用微信兼容模式。随后只在测试程序自己的窗口中检查组合键连发、其他按键中断、模拟输入标记、中文分段输入、鼠标活动、焦点保护和单次回车。不会打开微信，也不会向任何会话发消息。
- `.build/test-keys` 将 Carbon 事件定向交给测试进程，检查单键回填、短按组合键、长按松手和 Esc 取消。此项不注册全局热键，也不验证系统热键注册是否成功。
- `.build/test-browser 0` 用独立的临时 Chrome 配置打开本地 HTML 文件，验证文字、输入事件和回车次数。将编号换为 `1`、`2`、`3` 可分别测试空白 div、空编辑器和带已有文字的中英文长句。需要在「应用程序」目录安装 Google Chrome。
- `.build/test-browser 4` 通过本地页面模拟 Codex 的延迟焦点。启动时不强制开启浏览器辅助功能，先验证聚焦外层容器时不能输入，再验证编辑器就绪后可以识别，最后确认焦点移到另一个输入框时不会继续发送。此测试不会打开真实 Codex 对话。
- `.build/test-voice` 需要先启动「按住说话」并开启「识别成功后按回车」。确认光标在测试输入框里，再同时按住 `.` 和 `/` 说「今天天气不错」并松手。窗口接收到非空文字和回车后显示绿色提示。请自行核对识别内容。提前关闭窗口或等待超时会返回失败。
