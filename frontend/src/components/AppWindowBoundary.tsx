import { Component, type ReactNode } from 'react'

/** An app that fails to load must not unmount the other windows and their unsaved work. */
export default class AppWindowBoundary extends Component<{children:ReactNode;route:string},{failed:boolean}> {
  state={failed:false}
  static getDerivedStateFromError(){return {failed:true}}
  componentDidUpdate(previous:{route:string}){if(this.state.failed&&previous.route!==this.props.route)this.setState({failed:false})}
  render(){
    if(this.state.failed)return <div className="center stack" role="alert"><h2>Questa finestra non si è caricata</h2><p>Le altre app restano aperte. Salva il lavoro nelle altre finestre prima di ricaricare FamilOS.</p><button onClick={()=>window.location.reload()}>Ho salvato, ricarica FamilOS</button></div>
    return this.props.children
  }
}
