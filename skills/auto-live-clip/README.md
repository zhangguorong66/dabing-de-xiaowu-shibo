# AI 自动直播切片剪辑

课程标签 **大兵小屋** · v1.0.0

从直播回放、连麦或访谈中按语义挑选可独立观看的片段，转写并校对字幕，导出 MP4、SRT 和剪辑表。

[下载 WorkBuddy 技能 ZIP](auto-live-clip-v1.0.0.zip) · [查看 Skill](SKILL.md)

在 WorkBuddy 上传 ZIP，或将解压得到的 auto-live-clip 文件夹放入 Codex 的技能目录。运行需要 Python 3.9+、FFmpeg、FFprobe。转写依赖见 [requirements.txt](scripts/requirements.txt)，烧录字幕需 libass 和匹配的字体。

试用指令：把这场直播里能独立看懂的两段问答剪成短视频，加中文字幕并导出 MP4、SRT 和剪辑表。
