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
