import json, unittest
from unittest.mock import patch
import ink

class CanvasTests(unittest.TestCase):
    def setUp(self):
        self.board=dict(rect=[0,33,1460,915],pid=1,title="Test",new=True)
    @patch("ink.board",return_value=((1,"Test"),'Button "Drawing tool" = "Pen"'))
    def test_fit(self,_):
        points=[[[225,645],[325,905],[70,765],[225,645]]]
        moved=ink.plan(self.board,json.dumps(dict(strokes=points)))["ink"]["strokes"][0]
        self.assertEqual(moved,[[225,545],[325,805],[70,665],[225,545]])
        with self.assertRaises(ValueError):
            ink.plan(self.board,'{"strokes":[[[400,300],[2000,300]]]}')
    @patch("ink.board",return_value=((1,"Other"),'Button "Drawing tool" = "Pen"'))
    def test_board_switch(self,_):
        with self.assertRaises(ValueError):
            ink.plan(self.board,'{"strokes":[[[400,300],[450,300]]]}')
    def test_eraser(self):
        self.assertFalse(ink.pen('Button "Drawing tool" = "Eraser"'))
    @patch("ink.os.unlink")
    @patch("ink.board",return_value=((1,"Test"),""))
    @patch("ink.snapshot",return_value=("after",[0,33,1460,915]))
    @patch("ink.pixels")
    def test_visual_check(self,pixels,*_):
        before=(1460,915,lambda x,y:bytes(3))
        after=(1460,915,lambda x,y:b"white" if x==140 and y==180 else bytes(3))
        self.board.update(path="before",strokes=[[[140,180],[200,200]]])
        pixels.side_effect=[before,before,before,after]
        self.assertEqual(ink.verify(self.board,1)["outcome"],"partial")
        self.assertEqual(ink.verify(self.board,1)["outcome"],"verified")
    @patch("ink.cu")
    def test_missing_front_marker(self,cu):
        state='Freeform pid=123\n# window "Board"'
        cu.side_effect=[state,'Freeform [com.apple.freeform] front',state,'Finder [com.apple.finder] front']
        self.assertEqual(ink.board()[0],(123,"Board"))
        with self.assertRaises(ValueError):ink.board()
    @patch("ink.os.unlink")
    @patch("ink.cu")
    @patch("ink.board",return_value=((1,"Test"),'Button "Drawing tool" = "Pen"'))
    @patch("ink.snapshot")
    def test_palette_recovery(self,snapshot,board,cu,unlink):
        small=("palette",[0,0,200,396])
        usable=("canvas",[0,33,1460,915])
        snapshot.side_effect=[small,small,usable]
        self.assertEqual(ink.board_frame((1,"Test")),usable)
        self.assertEqual(unlink.call_count,2)
        self.assertIn("Window > Fill",cu.call_args.args[-1])
        snapshot.side_effect=[small]
        cu.reset_mock()
        with self.assertRaises(ValueError):ink.board_frame((2,"Other"))
        cu.assert_not_called()
    @patch('ink.shutil.which',return_value='cu')
    @patch('ink.board_frame',return_value=('frame',[0,33,1470,923]))
    @patch('ink.board')
    @patch('ink.cu')
    def test_full_size_picker(self,cu,board,*_):
        state='Button "Drawing tool" = "Pen"'
        board.side_effect=[((1,'Test'),state+' Button "Extra-fine" CheckBox "Eraser"'),((1,'Test'),state)]
        self.assertEqual(ink.prepare(dict(ink=True))['title'],'Test')
        self.assertEqual(cu.call_count,1)
        self.assertIn('Choose a drawing tool',cu.call_args.args[-1])
    def test_retry_and_select(self):
        previous=dict(target='board',outcome='partial')
        self.assertTrue(ink.wanted(dict(text='Try again',activity=previous)))
        for text in ['Select the drawing','Move the sketch','Do not draw','Stop drawing','Undo the sketch']:
            self.assertFalse(ink.wanted(dict(text=text,activity=previous)))
        self.assertFalse(ink.wanted(dict(text='Try again',activity=dict(target='board',outcome='verified'))))
    def test_drag(self):
        import live
        self.assertEqual(live.command(dict(verb='drag',on='10,20;30,40;50,60',text='')),('step',dict(drag=[[10,20],[30,40],[50,60]])))
        self.assertIsNone(live.command(dict(verb='drag',on='10,20;e3',text='')))
    def test_review(self):
        self.assertIsNone(ink.prepare(dict(ink=True,review=True)))
if __name__=="__main__":unittest.main()
