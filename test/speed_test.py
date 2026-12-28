"""Offline checks for the TerpPilot-inspired speed path."""
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import live


class SpeedPath(unittest.TestCase):
    def test_speed_first_skips_ordinary_bulk_check_but_keeps_risky_check(self):
        ordinary = live.needs_bulk_check(
            True, 'finish', 'verified', True, True, set(), False, False)
        risky = live.needs_bulk_check(
            True, 'finish', 'verified', True, True, set(), True, False)
        uncertain = live.needs_bulk_check(
            True, 'finish', 'reply', True, True, set(), False, True)
        thorough = live.needs_bulk_check(
            False, 'finish', 'verified', True, True, set(), False, False)
        self.assertFalse(ordinary)
        self.assertTrue(risky)
        self.assertTrue(uncertain)
        self.assertTrue(thorough)

    def test_compact_prompts_keep_the_command_contract(self):
        self.assertLess(len(live.SPEED_RULES), len(live.RULES) * .6)
        for phrase in ('Reply with JSON commands only', 'Deleting, sending, paying', 'Never repeat',
                       'use set with true or false', 'PopUpButton use set with the exact option',
                       'After a scene or window change', '"X, no wait, Y"',
                       'current control marks as available or selectable', 'matches two or more of their items equally', 'use the corrected value everywhere', 'cashed up, closed, locked'):
            self.assertIn(phrase, live.SPEED_RULES)
        self.assertNotIn('Web search is the only function you have.', live.SPEED_OFFLINE_RULES)

    def test_small_same_window_change_is_incremental(self):
        before = '# window "Planner"\n' + '\n'.join(
            f'e{i} Button "Item {i}"' for i in range(400))
        after = before.replace('Button "Item 20"', 'Button "Changed"')
        delta = live.changed_view(before, after)
        self.assertLess(len(delta), len(after) * .1)
        self.assertIn('Changed', delta)
        self.assertIn('Item 20', delta)

    def test_a_long_page_is_not_cut_in_the_middle(self):
        import foreground
        page = '# window "Print queue"\n' + '\n'.join(f'e{i} CheckBox "Staple" is not ticked (beside "Job {i}")' for i in range(600))
        self.assertGreater(len(page), 25000)
        self.assertEqual(foreground.shortened(page), page)
        self.assertEqual(foreground.observation(page), page)
        endless = foreground.shortened(page * 9)
        self.assertLess(len(endless), foreground.PAGE + 100)
        self.assertIn('omitted', endless)

    def test_a_redrawn_control_is_still_the_same_control(self):
        plan = '# window "Shop"\ne7 Button "More copies"\ne8 PopUpButton "Pick up at" = "Any"\ne9 Button "Edit"\ne10 Button "Edit"'
        now = '# window "Shop"\ne21 Button "More copies"\ne22 PopUpButton "Pick up at" = "Fernhill"\ne23 Button "Edit"'
        self.assertEqual(live.renumbered('e7', plan, now), 'e21')
        self.assertEqual(live.renumbered('e8', plan, now), 'e22')
        # One of several alike is a guess, even when only one is left.
        self.assertIsNone(live.renumbered('e9', plan, now))
        # Two now, none now, another kind of control, or an ID nobody knows.
        self.assertIsNone(live.renumbered('e7', plan, now + '\ne30 Button "More copies"'))
        self.assertIsNone(live.renumbered('e7', plan, now.replace('More copies', 'Fewer copies')))
        self.assertIsNone(live.renumbered('e7', plan, now.replace('Button "More', 'Link "More')))
        self.assertIsNone(live.renumbered('e99', plan, now))
        # Still there: nothing to do.
        self.assertIsNone(live.renumbered('e7', plan, plan))

    def test_one_of_many_alike_is_found_again_by_what_stands_above_it(self):
        shop=lambda i,n:f'e{i} Heading "{n}"\ne{i+1} StaticText = "Rated 4"\ne{i+2} Button "Details"\ne{i+3} Button "Directions"'
        plan='# window "Map"\n'+'\n'.join(shop(10*k,n) for k,n in enumerate(('Alder','Bolt','Copper'),1))
        now='# window "Map"\n'+'\n'.join([shop(110,'Alder'),'e119 StaticText = "Sunday 10 to 4"',shop(120,'Bolt'),shop(130,'Copper')])
        self.assertEqual(live.renumbered('e22',plan,now),'e122')
        self.assertEqual(live.renumbered('e32',plan,now),'e132')
        # Gone, or two that nothing tells apart.
        self.assertIsNone(live.renumbered('e32',plan,now.replace('Copper','Copse')))
        self.assertIsNone(live.renumbered('e22',plan,now.replace('Alder','Bolt').replace('"Sunday 10 to 4"','"Rated 4"')))

    def test_only_the_first_of_a_kind_is_held_up(self):
        words='move the menu to the top'
        l=live.Live('Queue','e1 Button "Move Lunch menu up"\ne2 Button "Move Dinner menu up"\ne3 Button "Move Pool rules up"\ne4 Button "Open Lunch menu"');l.begin()
        self.assertEqual(l.alike(dict(click='e1'),words),'Move Lunch menu up')
        self.assertEqual(l.alike(dict(click='e1'),words,mark=True),'Move Lunch menu up')
        self.assertIsNone(l.alike(dict(click='e2'),words))
        self.assertEqual(l.alike(dict(click='e3'),words),'Move Pool rules up')
        self.assertIsNone(l.alike(dict(click='e4'),words));self.assertIsNone(l.alike(dict(click='e3'),'move every one of them up'))

    def test_one_name_in_a_list_that_goes_on_may_not_be_the_only_one(self):
        view='# window "Vets"\ne1 StaticText = "Showing 8 of 24 records."\ne2 Row "2332 | Bella | Dog"\ne3 Button "Open record 2332, Bella"\ne4 Button "Show more records"'
        def why(words,view=view,step=dict(click='e3')):
            l=live.Live('Vets',view);l.begin();return l.namesake(step,words)
        self.assertIn('another Bella',why('Bella was weighed today, 12.4 kg. Please add it to her record.'))
        self.assertEqual(why('Open record 2332, Bella the beagle',view.replace('2332, Bella','2332, Bella Beagle')),'')
        self.assertEqual(why('Bella was weighed today',view.replace('e4 Button "Show more records"','').replace('Showing 8 of 24','All 8')),'')
        l=live.Live('Vets',view);l.begin();self.assertTrue(l.namesake(dict(click='e3'),'Bella was weighed'));self.assertEqual(l.namesake(dict(click='e3'),'Bella was weighed'),'')

    def test_product_group_unrelated_to_request_is_not_opened(self):
        view='''# window "Shop"
e1 Group "Bananas, 5 pack" = "Bananas, 5 pack · Quantity 2 · Rating for Bananas, 5 pack 4 out of 5"
e2 Button "Dairy & eggs" closed'''
        l=live.Live('Shop',view);l.begin()
        self.assertIn('not the item named',l.unrelated_item_group(dict(click='e1'),'give the yoghurt two stars'))
        self.assertEqual(l.unrelated_item_group(dict(click='e2'),'give the yoghurt two stars'),'')

    def test_explicit_pickup_location_is_checked_before_submit(self):
        view='''# window "Shop"
e1 PopUpButton "How to get it" = "Collect at the library desk"
e2 Button "Place order"'''
        l=live.Live('Shop',view);l.begin()
        self.assertIn('club night',l.explicit_location_mismatch([dict(click='e2')],'place the order and collect at club night'))
        self.assertEqual(l.explicit_location_mismatch([dict(click='e2')],'place the order and collect at the library desk'),'')

    def test_locked_record_is_not_replaced_by_a_copy(self):
        view='# window "Orders"\ne1 StaticText = "Cashed up at 18:10."\ne2 Button "Copy to today"\ne3 Button "Reopen order"'
        l=live.Live('Till',view);l.begin()
        self.assertIn('must stay unchanged',l.locked_replacement([dict(click='e2')],"Fix yesterday's order and add a note"))
        self.assertEqual(l.locked_replacement([dict(click='e2')],"Copy yesterday's order to today"),'')

    def test_a_field_that_belongs_to_somebody_they_never_named_is_looked_at(self):
        words='put my daughter’s mobile number down as 07700 900412'
        l=live.Live('Cards','e1 TextField "Mobile number for Casper"\ne2 TextField "Mobile number for Linnea"\ne3 TextField "Note"');l.begin()
        self.assertEqual(l.alike(dict(set='e1',value='1'),words),'Mobile number for Casper')
        self.assertIsNone(l.alike(dict(set='e3',value='1'),words));self.assertIsNone(l.alike(dict(set='e2',value='1'),'Linnea has a new mobile number'))

    def test_what_they_want_in_a_row_of_choices_goes_first(self):
        view='# window "Board"\ne1 Toggle "All rooms" off\ne2 Toggle "Kitchen" on\ne3 Toggle "Bathroom" off\ne4 Heading "Cards"\ne5 Toggle "Mute" on'
        def lane(*steps,writing=False):
            l=live.Live('Shop',view);l.begin();l.lines.extend(('step',s) for s in steps);l.writing=writing;return l
        off,on=dict(set='e2',value='false'),dict(set='e3',value='true')
        first=lambda l:(c:=l.next()) and c[1]['steps'][0]
        self.assertEqual(first(lane(off,on)),on)
        self.assertEqual(first(lane(off,dict(click='e3'))),dict(click='e3'))
        # More may follow. Alone it runs as written.
        self.assertIsNone(first(lane(off,writing=True)))
        self.assertEqual(first(lane(off)),off)
        # Once something else is chosen it is off by itself.
        l=lane(off,dict(click='e9'));l.view=view.replace('"Kitchen" on','"Kitchen" off').replace('"Bathroom" off','"Bathroom" on')
        self.assertEqual(first(l),dict(click='e9'))
        # A switch by itself is only a switch.
        mute=dict(set='e5',value='false');self.assertEqual(first(lane(mute,on)),mute)

    def test_navigation_change_gets_a_full_read(self):
        before = '# window "Planner"\n' + '\n'.join(
            f'e{i} Button "Item {i}"' for i in range(400))
        after = before.replace('# window "Planner"', '# window "Settings"')
        self.assertEqual(live.changed_view(before, after), after)


if __name__ == '__main__':
    unittest.main()
