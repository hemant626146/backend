const {test}=require('node:test');
const assert=require('node:assert/strict');
const {valid}=require('./server');
test('valid employee',()=>assert.ok(valid({name:'Asha',email:'asha@example.com'})));
test('invalid employee',()=>assert.ok(!valid({name:'',email:'invalid'})));
