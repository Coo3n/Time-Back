import datetime as dt
import unittest
from mac.focus import proxy_blocks

class Schedules(unittest.TestCase):
    def test_wildcards_cover_root_and_subdomains_with_specific_override(self):
        config = dict(enabled=True, start='19:00', end='20:00', days=[],
                      domains=['*.example.com'], apps=[])
        now = dt.datetime(2026, 11, 10, 12)
        for host in ('example.com', 'video.example.com', 'a.b.example.com'):
            self.assertTrue(proxy_blocks(config, host, now))
        self.assertFalse(proxy_blocks(config, 'badexample.com', now))
        config.update(domains=['*', 'example.com'], schedules={
            'domain:example.com': dict(start='11:00', end='13:00', days=[1])})
        self.assertTrue(proxy_blocks(config, 'elsewhere.com', now))
        self.assertFalse(proxy_blocks(config, 'example.com', now))

    def test_individual_window_and_inherited_window(self):
        config = dict(enabled=True, start="19:00", end="20:00", days=list(range(7)),
                      domains=["youtube.com", "reddit.com"], apps=[],
                      schedules={"domain:youtube.com": dict(start="21:00", end="22:00", days=[1])})
        for hour, youtube, reddit in [(19, True, False), (21, False, True), (22, True, True)]:
            now = dt.datetime(2026, 11, 10, hour, 30)
            self.assertEqual(proxy_blocks(config, "www.youtube.com", now), youtube)
            self.assertEqual(proxy_blocks(config, "reddit.com", now), reddit)
        config["schedules"] = {}
        self.assertFalse(proxy_blocks(config, "youtube.com", dt.datetime(2026, 11, 10, 19, 30)))

    def test_specific_domain_and_emergency(self):
        config = dict(enabled=True, start="19:00", end="20:00", days=[],
                      domains=["example.com", "video.example.com"], apps=[],
                      schedules={"domain:video.example.com": dict(start="23:00", end="01:00", days=[1])})
        now = dt.datetime(2026, 11, 11, 0, 30)
        self.assertFalse(proxy_blocks(config, "video.example.com", now))
        self.assertTrue(proxy_blocks(config, "other.example.com", now))
        config["pauseUntil"] = now.timestamp() + 900
        self.assertFalse(proxy_blocks(config, "other.example.com", now))
        self.assertTrue(proxy_blocks(config, "other.example.com", now + dt.timedelta(minutes=15)))

    def test_block_slots_overnight_and_domain_aliases(self):
        from shared.policy import validate_window, closed
        r = dict(enabled=True, scheduleMode='block', start="09:00", end="12:00", days=[0],
                 extraSlots=[dict(start="13:00", end="17:00", days=[0]),dict(start="23:00",end="02:00",days=[6])],
                 domains=['youtube.com','discord.com','studio.youtube.com'], apps=['game'],
                 schedules={'domain:studio.youtube.com':dict(start="13:00",end="16:00",days=[0])})
        validate_window(r)
        for day,hour,minute,expected in [(20,23,0,True),(21,1,59,True),(21,2,0,False),
                                         (21,9,0,True),(21,12,0,False),(21,13,0,True),
                                         (21,17,0,False),(22,13,15,False)]:
            now = dt.datetime(2026,12,day,hour,minute)
            self.assertEqual(closed(r,'app:game',now), expected)
            for host in ('www.youtube.com','youtu.be','r2.googlevideo.com','discord.com','media.discordapp.net','discord.gg'):
                self.assertEqual(proxy_blocks(r,host,now),expected,(host,now))
        self.assertFalse(proxy_blocks(r,'studio.youtube.com',dt.datetime(2026,12,21,13,1)))
        self.assertFalse(proxy_blocks(r,'notdiscord.com',dt.datetime(2026,12,21,13,1)))
        for bad in (dict(start='08:00',end='08:00',days=[1]),dict(start='25:00',end='09:00',days=[2]),
                    dict(start='08:00',end='09:00',days=[]),dict(start='08:00',end='09:00',days=[7]),None):
            with self.assertRaises(ValueError):
                validate_window(dict(r,extraSlots=[bad]))
