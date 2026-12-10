from faxel.engine import downloader


def test_lien_direct_reconnu():
    url = ("https://u14.vidzy.org/v/06/00019/abc/L_Impasse_1993_1080p_FR_EN_X264_AC3-mHDgz.mkv.mp4"
           "?t=xyz&s=1796844756&e=14400&f=95521&sp=1000")
    assert downloader.looks_like_media_url(url)
    assert not downloader.looks_like_media_url("https://www.youtube.com/watch?v=abc")
    assert not downloader.looks_like_media_url("ftp://exemple.org/film.mp4")


def test_nom_du_lien_direct():
    title, ext = downloader._direct_name("https://h.org/v/Mon_Film_2020.mkv.mp4?x=1")
    assert title == "Mon Film 2020" and ext == ".mp4"
    title, ext = downloader._direct_name("https://h.org/v/clip.webm")
    assert title == "clip" and ext == ".webm"
    title, ext = downloader._direct_name("https://h.org/stream", "audio/mpeg")
    assert ext == ".mp3"


def test_format_hors_liste_repris_au_lieu_d_echouer():
    from faxel.core import formats
    webm = [{"format_id": "43", "ext": "webm", "vcodec": "vp9", "acodec": "opus", "height": 720,
             "protocol": "https", "tbr": 900}]
    assert formats.choose(webm, "video", "1080p") is None          # strict : rien de lisible
    plan = formats.choose(webm, "video", "1080p", relaxed=True)    # relâché : on le prend
    assert plan and plan["mode"] == "single" and plan["video"]["format_id"] == "43"
    assert formats.choose([{"ext": "webm", "vcodec": "vp9", "acodec": "none", "height": 720,
                            "protocol": "https"}], "video", relaxed=True) is None   # sans son : non
