"""Writes the string catalogues from one table: Simplified as it stands in the code, Traditional and English beside it.
Run after changing a sentence: uv run python ios/tools/words.py (it says which sentences of the code are missing)."""
import json
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
# Simplified (the key) | Traditional | English; "a / b" in English is one / many of the first number
TABLE = """
播放今天的歌单 | 播放今天的歌單 | Play today’s songs
从头播放知音今天排好的歌 | 從頭播放知音今天排好的歌 | Plays the list Zhiyin made for today, from the top
今天的歌单 | 今天的歌單 | Today’s songs
下一首放《%@》 | 下一首放《%@》 | “%@” plays next
《%@》先不放了 | 《%@》先不放了 | “%@” won’t play for now
《%@》不再推荐 | 《%@》不再推薦 | “%@” won’t be suggested again
Apple Music 里没有《%@》，换下一首 | Apple Music 沒有《%@》，換下一首 | “%@” isn’t on Apple Music. On to the next one
Apple Music 里没有这几首 | Apple Music 裡沒有這幾首 | Apple Music doesn’t have these songs
没有连上 Apple Music，稍后再试 | 沒有連上 Apple Music，稍後再試 | Couldn’t reach Apple Music. Try again later
没有连上 YouTube，换个网络再试 | 沒有連上 YouTube，換個網路再試 | Couldn’t reach YouTube. Try another network
YouTube 现在不给你的网络放歌，换个网络再试 | YouTube 現在不讓你的網路放歌，換個網路再試 | YouTube isn’t playing songs on this network. Try another one
《%@》在你那里放不了，换下一首 | 《%@》在你那裡放不了，換下一首 | “%@” can’t be played where you are. On to the next one
YouTube 播放窗口 | YouTube 播放視窗 | YouTube player
你喜欢 %lld 首 | 你喜歡 %lld 首 | You like %lld song / You like %lld songs
播放 | 播放 | Play
你喜欢的 | 你喜歡的 | Songs you like
大家听得最多的 | 大家聽得最多的 | Most played
你还没喜欢过的 | 你還沒喜歡過的 | Ones you haven’t liked yet
专辑 | 專輯 | Albums
单曲 | 單曲 | Singles
相近的歌手 | 相近的歌手 | Similar artists
YouTube Music 里没有这位的歌手页 | YouTube Music 沒有這位的歌手頁 | YouTube Music has no page for this artist
%lld 首，你喜欢 %lld 首 | %lld 首，你喜歡 %lld 首 | %1$lld songs, you like %2$lld
%lld 首 | %lld 首 | %lld song / %lld songs
知音 | 知音 | Zhiyin
每天早上，从你喜欢的歌里排好一张新歌单。 | 每天早上，從你喜歡的歌裡排好一張新歌單。 | A new list every morning, made from the songs you like.
登录 | 登入 | Sign in
用你在知音网站上的账号 | 用你在知音網站上的帳戶 | With your account from the Zhiyin website
没有登录成功，再试一次 | 沒有登入成功，再試一次 | That didn’t work. Try again
账号与播放 | 帳戶與播放 | Account and playback
关闭 | 關閉 | Close
用什么放歌 | 用甚麼放歌 | Play songs with
账号 | 帳戶 | Account
在网站上管理账号 | 在網站上管理帳戶 | Manage your account on the website
语言 | 語言 | Language
隐私 | 私隱 | Privacy
退出登录 | 登出 | Sign out
退出后，这台手机上的曲库会删掉 | 登出後，這部手機上的曲庫會刪掉 | Signing out removes your library from this phone
这个 Apple 账号还没有订阅 | 這個 Apple 帳戶還沒有訂閱 | This Apple Account has no subscription yet
还没有允许知音使用 Apple Music | 還沒有允許知音使用 Apple Music | Zhiyin isn’t allowed to use Apple Music yet
全部 | 全部 | All
国语 | 國語 | Mandarin
粤语 | 粵語 | Cantonese
韩语 | 韓語 | Korean
日语 | 日語 | Japanese
英语 | 英語 | English
纯音乐 | 純音樂 | Instrumental
我的音乐 | 我的音樂 | My music
随机 | 隨機 | Shuffle
排序 | 排序 | Sort
按时间 | 按時間 | By date
按歌手 | 按歌手 | By artist
常听 | 常聽 | Most played by you
一行放几首 | 一行放幾首 | Songs per row
这里还没有歌 | 這裡還沒有歌 | No songs here yet
只喜欢过一首的歌手 | 只喜歡過一首的歌手 | Artists you like one song by
年份 | 年份 | Year
你还没听过的 | 你還沒聽過的 | You haven’t heard these
你的 %lld 首 | 你的 %lld 首 | Your %lld song / Your %lld songs
收起 | 收起 | Close player
歌词 | 歌詞 | Lyrics
播放到别的设备 | 播放到別的裝置 | Play on another device
接下来 | 接下來 | Up next
不想听这首 | 不想聽這首 | Not this one
上一首 | 上一首 | Previous
暂停 | 暫停 | Pause
下一首 | 下一首 | Next
更多 | 更多 | More
进度 | 進度 | Position
这首没有找到歌词 | 這首沒有找到歌詞 | No lyrics found for this one
不再喜欢 | 不再喜歡 | Unlike
喜欢 | 喜歡 | Like
下一首放 | 下一首放 | Play next
分享 | 分享 | Share
不想听 | 不想聽 | Not for me
新 | 新 | New
再听 | 再聽 | Again
返回 | 返回 | Back
这一页没有读出来 | 這一頁沒有讀出來 | This page didn’t load
再试一次 | 再試一次 | Try again
没有连上知音 | 沒有連上知音 | Couldn’t reach Zhiyin
今天 | 今天 | Today
搜索 | 搜尋 | Search
打开播放页 | 打開播放頁 | Open player
撤销 | 復原 | Undo
「%@」排好了 | 「%@」排好了 | “%@” is ready
没有排出来，换个说法再试 | 沒有排出來，換個說法再試 | Couldn’t make a list from that. Try saying it another way
没有连上，稍后再试 | 沒有連上，稍後再試 | No connection. Try again later
歌名、歌手，或者一句话 | 歌名、歌手，或者一句話 | A song, an artist, or a sentence
清空 | 清空 | Clear
你说过的 | 你說過的 | Lists you asked for
你放得最多的 | 你放得最多的 | You play these most
你的 | 你的 | Yours
按这句话排一张歌单 | 按這句話排一張歌單 | Make a list from this
歌手 | 歌手 | Artists
没有找到。换个写法，或者只写歌手名试试。 | 沒有找到。換個寫法，或者只寫歌手名試試。 | Nothing found. Try another spelling, or only the artist.
现在连不上，只能找到你自己的歌。 | 現在連不上，只能找到你自己的歌。 | No connection, so only your own songs can be found.
正在排「%@」 | 正在排「%@」 | Making “%@”
大约一分钟，可以先去听别的 | 大約一分鐘，可以先去聽別的 | About a minute. Keep listening meanwhile
全部 %lld 首 | 全部 %lld 首 | All %lld song / All %lld songs
往年的这几天，你喜欢上的 | 往年的這幾天，你喜歡上的 | Liked this week in other years
有一阵没听了 | 有一陣沒聽了 | It’s been a while
你喜欢的歌手，今年的新歌 | 你喜歡的歌手，今年的新歌 | New this year from artists you like
从这首起交给 YouTube Music | 從這首起交給 YouTube Music | Hands the list to YouTube Music from this song on
单曲循环 | 單曲循環 | Repeat this song
去 YouTube Music 放 | 到 YouTube Music 播放 | Play in YouTube Music
后面的换了个顺序 | 後面的換了個順序 | New order for what comes next
在知音里开一个视频窗口。离开知音或锁屏就停 | 在知音裡開一個影片視窗。離開知音或鎖屏就停 | In a video window here. Stops when you lock the phone or leave Zhiyin
就在知音里放，锁屏不停 | 就在知音裡放，鎖屏不停 | Right here, and on with the phone locked
就在知音里放，锁屏不停，要有订阅 | 就在知音裡放，鎖屏不停，要有訂閱 | Right here, and on with the phone locked. Needs a subscription
知音排歌，它来放。锁屏不停，要有 Premium | 知音排歌，它來放。鎖屏不停，要有 Premium | Zhiyin makes the list, it plays on with the phone locked. Needs Premium
离开知音，YouTube 窗口就停 | 離開知音，YouTube 視窗就停 | The YouTube window stops when you leave
锁屏也放 | 鎖屏也放 | Keep playing
锁屏接着听 | 鎖屏接著聽 | Listen with phone locked
%lld 首，%@，%lld 首新的 | %1$lld 首，%2$@，%3$lld 首新的 | %1$lld songs, %2$@, %3$lld new
"""
INFO = {"CFBundleDisplayName": ("知音", "知音", "Zhiyin"),
        "NSAppleMusicUsageDescription": ("用你的 Apple Music 播放整首歌，锁屏也不停。", "用你的 Apple Music 播放整首歌，鎖屏也不停。",
                                         "To play whole songs from your Apple Music, also when the phone is locked.")}
SHORT = {"用${applicationName}播放今天的歌单": ("用${applicationName}播放今天的歌單", "Play today’s songs in ${applicationName}")}


def unit(v): return {"stringUnit": {"state": "translated", "value": v}}


def write(name, strings):
    (HERE / "Zhiyin/Resources" / name).write_text(json.dumps({"sourceLanguage": "zh-Hans", "version": "1.0", "strings": strings}, ensure_ascii=False, indent=1) + "\n")


rows = [[c.strip() for c in ln.split(" | ")] for ln in TABLE.strip().splitlines()]
out = {}
for k, hant, en in rows:
    if " / " in en:
        one, many = en.split(" / ")
        e = {"variations": {"plural": {"one": unit(one), "other": unit(many)}}}
    else:
        e = unit(en)
    out[k] = {"extractionState": "manual", "localizations": {"zh-Hant": unit(hant), "en": e}}
write("Localizable.xcstrings", out)
write("InfoPlist.xcstrings", {k: {"extractionState": "manual", "localizations": {"zh-Hans": unit(a), "zh-Hant": unit(b), "en": unit(c)}} for k, (a, b, c) in INFO.items()})
write("AppShortcuts.xcstrings", {k: {"extractionState": "manual", "localizations": {"zh-Hant": unit(b), "en": unit(c)}} for k, (b, c) in SHORT.items()})

# every Chinese sentence in the code has its row
han = re.compile(r"[\u4e00-\u9fff]")
said = set()
for p in (HERE / "Zhiyin").rglob("*.swift"):
    code = "\n".join(re.sub(r"(^|\s)//.*", "", ln) for ln in p.read_text().splitlines())
    for m in re.finditer(r'"((?:[^"\\\n]|\\\((?:[^()]|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))*\)|\\.)*)"', code):
        if han.search(re.sub(r"\\\(.*?\)", "", m[1])):
            said.add(re.sub(r"%(lld|@)", "%", re.sub(r"\\\((?:[^()]|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))*\)", "%", m[1])))
have = {re.sub(r"%(lld|@)", "%", k) for k in out}
print("missing:", sorted(said - have))
print("unused:", sorted(have - said))
