import os, shutil, sys, tempfile, unittest
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import files, live


class Files(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp()
        self.was, files.HOME = files.HOME, self.home
        was = os.environ['HOME']; self.addCleanup(os.environ.__setitem__, 'HOME', was)
        os.environ['HOME'] = self.home
        self.box = os.path.join(self.home, 'Desktop', 'box')
        os.makedirs(self.box)
        for name, text in (('a.txt', 'one'), ('b.txt', 'two'), ('.secret', 'no')):
            with open(os.path.join(self.box, name), 'w') as f:
                f.write(text)

    def tearDown(self):
        files.HOME = self.was
        shutil.rmtree(self.home)

    def test_read_list_add_and_move(self):
        self.assertNotIn('secret', files.run('Desktop/box', 'list')[1])
        self.assertIn('one', files.run('~/Desktop/box/a.txt', 'read')[1])
        self.assertTrue(files.run('Desktop/box/a.txt', 'add three')[0])
        self.assertEqual(open(os.path.join(self.box, 'a.txt')).read(), 'one\nthree\n')
        self.assertTrue(files.run('Desktop/box/texts', 'folder')[0])
        self.assertTrue(files.run('Desktop/box/a.txt', 'move Desktop/box/texts')[0])
        self.assertTrue(os.path.exists(os.path.join(self.box, 'texts', 'a.txt')))

    def test_never_overwrites(self):
        ok, why = files.run('Desktop/box/a.txt', 'move Desktop/box/b.txt')
        self.assertFalse(ok)
        self.assertEqual(open(os.path.join(self.box, 'b.txt')).read(), 'two')

    def test_stays_inside(self):
        os.symlink('/etc', os.path.join(self.box, 'out'))
        for path in ('/etc/hosts', '~/.ssh/id', 'Desktop/box/.secret', 'Desktop/box/out/hosts', 'Desktop/../Library/x', 'Library/x'):
            self.assertFalse(files.run(path, 'read')[0], path)
        self.assertFalse(files.run('Desktop/box/a.txt', 'move ~/.zshrc')[0])
        self.assertFalse(files.run('Desktop/box/a.txt', 'delete')[0])

    def test_is_a_step_of_the_fast_plan(self):
        item = dict(verb='file', on='~/Desktop/x.txt', text='read')
        self.assertEqual(live.command(item), ('file', ('~/Desktop/x.txt', 'read')))


if __name__ == '__main__':
    unittest.main()
