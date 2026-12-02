"""仅用合成 typetree 验证转换契约；不依赖游戏资源。"""
import contextlib
import io
import json
import math
from pathlib import Path
import tempfile
import unittest

from avg_fx_extract import convert, gradient, particle_gradient, path_id
import struct
import zlib
from avg_fx_mesh import animation_tracks, evaluate, property_values, mesh_geometry, select_prefab, bake_material


def ref(pid, file=0):
    return {'m_PathID': pid, 'm_FileID': file}


def transform(go, parent=0, position=(0, 0), scale=(1, 1), angle=0.0):
    return {'m_GameObject': ref(go), 'm_Father': ref(parent),
            'm_LocalPosition': dict(x=position[0], y=position[1], z=0),
            'm_LocalScale': dict(x=scale[0], y=scale[1], z=1),
            'm_LocalRotation': dict(x=0, y=0, z=math.sin(angle/2), w=math.cos(angle/2))}


class ExtractTest(unittest.TestCase):
    def test_independent_renderer_transform_and_size(self):
        ps = {'m_GameObject': ref(2), 'InitialModule': {
            'startSize': {'scalar': 2}, 'startSizeY': {'scalar': .1}, 'size3D': False},
            **{key: {} for key in ('ShapeModule', 'UVModule', 'SizeModule', 'ColorModule',
                                  'RotationModule', 'VelocityModule', 'NoiseModule', 'EmissionModule')}}
        tree = {'1': {'m_Name': 'root'}, '2': {'m_Name': 'fire'},
                '3': transform(1, scale=(2, 2), angle=math.pi/2),
                '4': transform(2, parent=3, position=(10, 0)), '5': ps,
                '6': {'m_GameObject': ref(2), 'm_Materials': [ref(7)]},
                '7': {'m_SavedProperties': {'m_TexEnvs': [['_MainTex', {'m_Texture': ref(8), 'm_Scale': dict(x=1, y=1), 'm_Offset': dict(x=0, y=0)}]]}},
                '8': {'m_Name': 'synthetic'}, '9': {'_effectDuration': 2, '_isLoop': True}}
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / 'TT_test_fx.ab.json'
            source.write_text(json.dumps({'asset': tree}), encoding='utf-8')
            (root / 'synthetic.png').write_bytes(b'fixture-only')
            with contextlib.redirect_stdout(io.StringIO()):
                result = convert(source, root / 'out')
            e = result['emitters'][0]
            self.assertEqual(e['kind'], 'particle')
            self.assertNotIn('emissionBasis', e)
            self.assertAlmostEqual(e['position'][0], 0)
            self.assertAlmostEqual(e['position'][1], 20)
            self.assertEqual(e['sizeY'], e['size'])
            self.assertEqual(e['scale'], [2, 2])
            self.assertEqual((root / 'out/test_fx/synthetic.png').read_bytes(), b'fixture-only')
            self.assertEqual(len(result['sourceSha256']), 64)
            from importlib import import_module
            Image = import_module('PIL.Image')
            Image.new('RGBA', (2, 2), 'white').save(root / 'synthetic.png')
            tree['4']['m_LocalRotation'] = dict(x=math.sqrt(.5), y=0, z=0, w=math.sqrt(.5))
            ps['ShapeModule'] = dict(enabled=True, type=5, m_Scale=dict(x=4, y=0, z=6))
            ps['VelocityModule'] = dict(enabled=True, z=dict(scalar=2))
            tree['7']['m_Shader'] = ref(10)
            shader = {'m_ParsedForm': dict(m_Name='Torappu/Particles/AlphaBlend',
                      m_SubShaders=[{'m_Passes': [{'m_State': {'rtBlend0': {
                      'srcBlend': dict(val=5), 'destBlend': dict(val=10)}}}]}])}
            source.write_text(json.dumps({'asset': tree}), encoding='utf-8')
            with contextlib.redirect_stdout(io.StringIO()):
                projected = convert(source, root / 'projected', shaders={'10': shader}, project_particles=True)
            p = projected['emitters'][0]
            self.assertAlmostEqual(p['emissionBasis'][2][0], 2)
            self.assertAlmostEqual(p['emissionBasis'][2][1], 0)
            self.assertEqual(p['shape']['scale'], [4, 0, 6])
            self.assertEqual(p['velocity']['z']['scalar'], 2)
            self.assertEqual(p['material']['dstBlend'], 10)
            self.assertEqual(p['material']['colorMultiplier'], 2)
            (root / 'synthetic.png').unlink()
            with self.assertRaises(FileNotFoundError), contextlib.redirect_stdout(io.StringIO()):
                convert(source, root / 'other')

    def test_external_reference_does_not_resolve_local_id(self):
        self.assertEqual(path_id(ref(12, file=1)), '')
        self.assertEqual(path_id(ref(12)), '12')

    def test_gradient_combines_alpha_and_color_timeline(self):
        stops = gradient({'m_NumColorKeys': 2, 'm_NumAlphaKeys': 2,
                          'ctime0': 0, 'ctime1': 65535, 'atime0': 0, 'atime1': 32768,
                          'key0': dict(r=1, g=0, b=0, a=0),
                          'key1': dict(r=0, g=1, b=0, a=1)})
        self.assertEqual(len(stops), 3)
        self.assertAlmostEqual(stops[1][1], .5, places=4)
        self.assertEqual(stops[1][4], 1)
        self.assertEqual(stops[-1], [1, 0, 1, 0, 1])

    def test_constant_particle_color_is_not_replaced_with_white_gradient(self):
        self.assertEqual(particle_gradient({'minMaxState': 0, 'maxColor': dict(r=1, g=0, b=0, a=.5)}),
                         [[0, 1, 0, 0, .5], [1, 1, 0, 0, .5]])

    def test_two_start_colors_preserve_transparency_and_tint(self):
        self.assertEqual(particle_gradient({
            'minMaxState': 2, 'minColor': dict(r=.4, g=.3, b=.2, a=.25),
            'maxColor': dict(r=1, g=.9, b=.7, a=.6)}),
            [[0, .4, .3, .2, .25], [1, 1, .9, .7, .6]])

    def test_dense_material_track_interpolates_between_samples(self):
        clip = {'m_MuscleClip': {'m_Clip': {'data': {
            'm_StreamedClip': {'curveCount': 0, 'data': []},
            'm_DenseClip': {'m_CurveCount': 1, 'm_SampleArray': [0, 1], 'm_BeginTime': 0, 'm_SampleRate': 10},
            'm_ConstantClip': {'data': []}}}},
            'm_ClipBindingConstant': {'genericBindings': [dict(typeID=23, customType=22, attribute=0)]}}
        self.assertAlmostEqual(evaluate(animation_tracks(clip)[0][1], .05), .5)

    def test_mesh_binary_and_quaternion_survive_export(self):
        raw = struct.pack('<3f4B2f', 1, 2, 3, 240, 255, 255, 255, .25, .75)
        channels = [{'stream': 0, 'offset': 0, 'format': 0, 'dimension': 3},
                    {'stream': 0, 'offset': 0, 'format': 0, 'dimension': 0},
                    {'stream': 0, 'offset': 0, 'format': 0, 'dimension': 0},
                    {'stream': 0, 'offset': 12, 'format': 2, 'dimension': 4},
                    {'stream': 0, 'offset': 16, 'format': 0, 'dimension': 2}]
        mesh = {'m_VertexData': {'m_VertexCount': 1, 'm_Channels': channels,
                                'm_DataSize': raw.decode('utf8', 'surrogateescape')},
                'm_IndexBuffer': [0]*6}
        t = {'m_LocalPosition': dict(x=10, y=0, z=0), 'm_LocalScale': dict(x=2, y=2, z=2),
             'm_LocalRotation': dict(x=math.sin(math.pi/4), y=0, z=0, w=math.cos(math.pi/4))}
        result = mesh_geometry(mesh, [t])
        for actual, expected in zip(result['positions'][0], [12, -6, 4]):
            self.assertAlmostEqual(actual, expected)
        self.assertEqual(result['colors'][0], [240, 255, 255, 255])
        self.assertEqual(result['uv'][0], [.25, .75])

    def test_streamed_material_curve_and_binding_hash(self):
        raw = struct.pack('<fII4f', 0, 1, 0, 0, 0, 2, .25)
        binding = dict(path=zlib.crc32(b'child'), attribute=0x80000000 | (zlib.crc32(b'_Amount') & 0x0fffffff), typeID=23, customType=22)
        clip = {'m_MuscleClip': {'m_Clip': {'data': {
            'm_StreamedClip': {'curveCount': 1, 'data': list(struct.unpack('<%dI' % (len(raw)//4), raw))},
            'm_DenseClip': {'m_CurveCount': 0}, 'm_ConstantClip': {'data': []}}}},
            'm_ClipBindingConstant': {'genericBindings': [binding]}}
        tracks = animation_tracks(clip)
        self.assertAlmostEqual(evaluate(tracks[0][1], .1), .45)
        floats, _ = property_values({'m_SavedProperties': {'m_Floats': [['_Amount', 0]]}}, tracks, 'child', .1)
        self.assertAlmostEqual(floats['_Amount'], .45)

    def test_prefab_selection_excludes_other_scene_objects(self):
        tree = {'1': {'m_Name': 'wanted', 'm_Component': []},
                '2': {'m_Name': 'other', 'm_Component': []},
                '3': transform(1), '4': transform(2),
                '5': {'m_GameObject': ref(2), '_effectDuration': 99},
                '6': {'m_Name': 'shared_material'}}
        selected = select_prefab(tree, 'wanted')
        self.assertEqual(set(selected), {'1', '3', '6'})

    def test_animator_reference_and_transform_binding_width(self):
        from avg_fx_mesh import prefab_tracks, sample_transform
        bindings = [dict(path=0, typeID=4, customType=4, attribute=4),
                    dict(path=0, typeID=23, customType=22, attribute=0x80000000),
                    dict(path=0, typeID=1, customType=0, attribute=2086281974)]
        clip = {'m_Name': 'different_from_prefab', 'm_MuscleClip': {'m_Clip': {'data': {
            'm_StreamedClip': {'data': [], 'curveCount': 0},
            'm_DenseClip': {'m_CurveCount': 0},
            'm_ConstantClip': {'data': [0, 0, 90, .6, 0]}}}},
            'm_ClipBindingConstant': {'genericBindings': bindings}}
        tree = {'1': {'m_GameObject': {'m_PathID': 2}, 'm_Controller': {'m_PathID': 3}},
                '2': {'m_Name': 'root', 'm_IsActive': 1},
                '3': {'m_AnimationClips': [{'m_PathID': 4}]}, '4': clip}
        transform = {'m_GameObject': {'m_PathID': 2}, 'm_Father': {'m_PathID': 0},
                     'm_LocalPosition': dict(x=0,y=0,z=0), 'm_LocalScale': dict(x=1,y=1,z=1),
                     'm_LocalRotation': dict(x=0,y=0,z=0,w=1)}
        tree['5'] = transform
        tracks = prefab_tracks(tree, 'root')
        self.assertEqual(len(tracks), 5)
        self.assertEqual(evaluate(tracks[3][1], 0), .6)
        origin, basis, active = sample_transform(tree, [transform], tracks, 0)
        self.assertFalse(active)
        self.assertAlmostEqual(basis[0][0], 0)
        self.assertAlmostEqual(basis[0][1], 1)

    def test_mesh_bake_uv_tween_and_alpha_blend_intensity(self):
        from importlib import import_module
        Image = import_module('PIL.Image')

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / 'out'
            target.mkdir()

            image = Image.new('RGBA', (2, 1))
            image.putdata([(100, 0, 0, 255), (0, 100, 0, 255)])
            image.save(root / 'main.png')
            tree = {'1': {'m_Name': 'main'}}
            material = {'m_SavedProperties': {
                'm_TexEnvs': [['_MainTex', {'m_Texture': ref(1), 'm_Scale': dict(x=1, y=1), 'm_Offset': dict(x=0, y=0)}]],
                'm_Floats': [],
                'm_Colors': [['_TintColor', dict(r=1, g=1, b=1, a=1)],
                             ['_UVTween', dict(r=.5, g=0, b=0, a=0)]]}}
            shader = {'m_ParsedForm': {'m_Name': 'Torappu/Particles/Dissolve/Dissolve AB UVTween',
                       'm_SubShaders': [{'m_Passes': [{'m_State': {'rtBlend0': {
                           'srcBlend': {'val': 1}, 'destBlend': {'val': 1}}}}]}]}}
            bake_material(material, shader, [], 'root', tree,
                                  root / 'source.json', target, 'tween.png', 1)
            atlas = Image.open(target / 'tween.png')
            self.assertEqual(atlas.getpixel((0, 0)), (200, 0, 0, 255))
            self.assertEqual(atlas.getpixel((14, 1)), (0, 200, 0, 255))


            shader['m_ParsedForm']['m_Name'] = 'Torappu/Particles/AlphaBlend'
            material['m_SavedProperties']['m_Colors'] = [['_TintColor', dict(r=1, g=1, b=1, a=1)]]
            material['m_SavedProperties']['m_Floats'] = [['_PremultiplyAlpha', 5]]
            shader['m_ParsedForm']['m_SubShaders'][0]['m_Passes'][0]['m_State']['rtBlend0']['srcBlend'] = {'val': 0, 'name': '_PremultiplyAlpha'}
            result = bake_material(material, shader, [], 'root', tree,
                          root / 'source.json', target, 'alpha.png', 0)
            self.assertEqual(Image.open(target / 'alpha.png').getpixel((0, 0)), (100, 0, 0, 255))
            self.assertEqual(result['srcBlend'], 5)

            shader['m_ParsedForm']['m_Name'] = 'Torappu/Particles/Ram/Disturb(CustomData)'
            bake_material(material, shader, [], 'root', tree,
                          root / 'source.json', target, 'ram.png', 0)
            self.assertTrue((target / 'ram.png').is_file())
    def test_particle_dissolve_scrolls_mask_and_repeats_without_clamping(self):
        from importlib import import_module
        Image = import_module('PIL.Image')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            Image.new('RGBA', (2, 2), 'white').save(root / 'main.png')
            mask = Image.new('RGBA', (1, 2))
            mask.putdata([(0, 0, 0, 255), (255, 255, 255, 255)])
            mask.save(root / 'mask.png')
            material = {'m_SavedProperties': {
                'm_TexEnvs': [[name, {'m_Texture': ref(pid), 'm_Scale': dict(x=1, y=1), 'm_Offset': dict(x=0, y=0)}] for name, pid in [('_MainTex', 1), ('_DissolveTex', 2)]],
                'm_Floats': [['_Amount', .5], ['_BorderWidth', .1]],
                'm_Colors': [['_UVTween', dict(r=0, g=0, b=0, a=.5)],
                             ['_TintColor', dict(r=.5, g=.4, b=.3, a=.2)]]}}
            shader = {'m_ParsedForm': {'m_Name': 'Torappu/Particles/Dissolve/Dissolve AB UVTween',
                'm_SubShaders': [{'m_Passes': [{'m_State': {'rtBlend0': {
                    'srcBlend': {'val': 5}, 'destBlend': {'val': 10}}}}]}]}}
            result = bake_material(material, shader, [], '', {'1': {'m_Name': 'main'}, '2': {'m_Name': 'mask'}},
                                   root / 'source.json', root, 'atlas.png', 0, particle=True)
            self.assertEqual(result['frames']['count'], 60)
            self.assertTrue(result['frames']['loop'])
            self.assertEqual(result['tint'], [.5, .4, .3, .2])

            self.assertEqual(result['colorMultiplier'], 2)
            atlas = Image.open(root / 'atlas.png')
            self.assertNotEqual(atlas.getpixel((0, 0))[3], atlas.getpixel((12, 6))[3])

    def test_clamp_velocity_and_stretched_billboard_align_u_export(self):
        from importlib import import_module
        Image = import_module('PIL.Image')
        ps = {'m_GameObject': ref(2), 'InitialModule': {
            'startSize': {'scalar': .2}, 'startSpeed': {'scalar': 20}},
            'ClampVelocityModule': {
                'enabled': True, 'dampen': .2,
                'magnitude': {'minMaxState': 0, 'scalar': 4.0}},
            **{key: {} for key in ('ShapeModule', 'UVModule', 'SizeModule', 'ColorModule',
                                  'RotationModule', 'VelocityModule', 'NoiseModule', 'EmissionModule')}}
        tree = {'1': {'m_Name': 'root'}, '2': {'m_Name': 'speedline'},
                '3': transform(1), '4': transform(2, parent=3), '5': ps,
                '6': {'m_GameObject': ref(2), 'm_RenderMode': 1, 'm_LengthScale': -30.0,
                      'm_Pivot': dict(x=0, y=.24, z=0), 'm_Materials': [ref(7)]},
                '7': {'m_Shader': ref(10), 'm_SavedProperties': {
                    'm_TexEnvs': [['_MainTex', {'m_Texture': ref(8), 'm_Scale': dict(x=1, y=1), 'm_Offset': dict(x=0, y=0)}]]}},
                '8': {'m_Name': 'streak'}, '9': {'_effectDuration': 1, '_isLoop': True}}
        shader = {'m_ParsedForm': dict(m_Name='Torappu/Particles/Additive',
                  m_SubShaders=[{'m_Passes': [{'m_State': {'rtBlend0': {
                  'srcBlend': dict(val=5), 'destBlend': dict(val=1)}}}]}])}
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / 'TT_speed.ab.json'
            source.write_text(json.dumps({'asset': tree}), encoding='utf-8')
            Image.new('RGBA', (4, 4), 'white').save(root / 'streak.png')
            with contextlib.redirect_stdout(io.StringIO()):
                legacy = convert(source, root / 'legacy')
                projected = convert(source, root / 'proj', shaders={'10': shader}, project_particles=True)
            le = legacy['emitters'][0]
            self.assertNotIn('stretchAlignU', le)
            self.assertEqual(le['limitVelocity']['dampen'], .2)
            self.assertEqual(le['limitVelocity']['magnitude']['scalar'], 4.0)
            pe = projected['emitters'][0]
            self.assertTrue(pe['stretchAlignU'])
            self.assertEqual(pe['material']['dstBlend'], 1)
            self.assertEqual(pe['limitVelocity']['dampen'], .2)

if __name__ == '__main__':
    unittest.main()
